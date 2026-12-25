# End-to-End Request IDs (`X-Request-ID`) & Distributed Tracing — Implementation Plan

> **Target Platform:** Harborline Microservices Ecosystem  
> **Scope:** OpenResty Edge Gateway, REST BFF (`harborline-api`), gRPC Microservices, Transactional Outbox, Redis Streams, and Grafana Loki  
> **Key Standard:** `X-Request-ID` / W3C Trace Context / SLF4J MDC Logging  
> **Master Reference:** [`AGENTS.md`](../../AGENTS.md) & [`docs/infrastructure/deployment_design.md`](../infrastructure/deployment_design.md)

---

## 1. Executive Summary & Objective

In a distributed microservices platform with 9+ services, asynchronous workers, and Redis Streams, debugging an issue without an end-to-end trace ID requires searching across multiple container logs guessing timestamps and user IDs.

This initiative introduces a **Unified Request ID Lifecycle** standardized on the industry-wide **`X-Request-ID`** convention:
1. **Edge Ingress Generation:** The OpenResty Ingress Gateway ([`harborline-gateway`](../../harborline-gateway)) captures any client-provided `X-Request-ID` or automatically generates one using Nginx's native C-level `$request_id` variable (16-byte random hex string). It propagates this upstream and echoes it back in HTTP response headers.
2. **Context Propagation (HTTP &rarr; gRPC):** The BFF gateway ([`harborline-api`](../../harborline-api)) captures the ID into SLF4J's `MDC` (Mapped Diagnostic Context as `requestId`) and forwards it across internal gRPC service calls via gRPC client/server metadata interceptors (`x-request-id`).
3. **Asynchronous Event Continuity:** The Tiered Hybrid Transactional Outbox (`ChronicleOutboxPublisher` / `ChronicleOutboxFlusher` in [`harborline-common-stateful`](../../harborline-common-stateful)) and Valkey/Redis Streams ([`harborline-common`](../../harborline-common)) preserve the `requestId` inside event envelopes so background consumers and ClickHouse rollups maintain the exact same trace.
4. **Log Observability & Client Support:** Every log line written across all containers prints `[reqId=...]`, allowing platform engineers to paste a single ID into Grafana Loki and see the entire distributed request journey in seconds.

---

## 2. End-to-End Lifecycle Topology

```mermaid
sequenceDiagram
    autonumber
    actor Client as Web / Mobile / Publisher
    participant Gateway as OpenResty Ingress (:443)
    participant API as BFF Router (harborline-api)
    participant Core as Backend Microservice (posts/podcasts)
    participant Outbox as OutboxWorker & PostgreSQL
    participant Stream as Redis Stream (stream:*)
    participant Consumer as Async Listener (statistics/feeds)
    participant Loki as Grafana Loki

    Client->>Gateway: POST /api/v1/podcasts/shows (Optional: X-Request-ID)
    Note over Gateway: If missing, assign native $request_id.<br/>Attach to request & response headers.
    Gateway->>API: HTTP POST (Header: X-Request-ID: c94c0519a71348da)
    
    Note over API: RequestIdFilter:<br/>MDC.put("requestId", "c94c0519a71348da")
    API->>Loki: Log: [reqId=c94c0519a71348da] Incoming createShow request
    
    API->>Core: gRPC CreateShow (Metadata: x-request-id: c94c0519a71348da)
    Note over Core: gRPC Server Interceptor:<br/>MDC.put("requestId", "c94c0519a71348da")
    Core->>Loki: Log: [reqId=c94c0519a71348da] Persisting show to database
    
    Core->>Outbox: INSERT INTO outbox (request_id = 'c94c0519a71348da', ...)
    Core-->>API: gRPC Response OK
    API-->>Gateway: HTTP 201 Created (Header: X-Request-ID: c94c0519a71348da)
    Gateway-->>Client: HTTP 201 Created (Header: X-Request-ID: c94c0519a71348da)
    
    Note over Outbox: OutboxWorker claims event
    Outbox->>Stream: XADD stream:podcasts (payload.requestId = 'c94c0519a71348da')
    
    Stream->>Consumer: XREADGROUP event
    Note over Consumer: Stream Listener:<br/>MDC.put("requestId", event.requestId)
    Consumer->>Loki: Log: [reqId=c94c0519a71348da] Updating ClickHouse show statistics
```

---

## 3. Detailed Architecture Specifications

### 3.1 Edge Ingress Gateway ([`harborline-gateway/conf.d/gateway.conf`](../../harborline-gateway/conf.d/gateway.conf))
OpenResty natively provides the high-performance `$request_id` variable (16-byte random hex string). We preserve client-provided headers or fallback to `$request_id`:

```nginx
# Extract client X-Request-ID or assign native OpenResty $request_id
set $req_id $http_x_request_id;
if ($req_id = "") {
    set $req_id $request_id;
}

# Forward to upstream microservices
proxy_set_header X-Request-ID $req_id;

# Echo back to client in response
add_header X-Request-ID $req_id always;
```

---

### 3.2 REST API BFF Layer ([`harborline-api`](../../harborline-api))
Add `RequestIdFilter` (`OncePerRequestFilter`):
1. Extracts `X-Request-ID` header (generates UUID fallback if absent).
2. Populates SLF4J MDC: `MDC.put("requestId", reqId)`.
3. Injects `X-Request-ID` into the response headers.
4. Cleans up in `finally { MDC.remove("requestId"); }`.

```java
@Component
@Order(Ordered.HIGHEST_PRECEDENCE)
public class RequestIdFilter extends OncePerRequestFilter {
    public static final String HEADER_REQUEST_ID = "X-Request-ID";
    public static final String MDC_REQUEST_ID_KEY = "requestId";

    @Override
    protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain filterChain)
            throws ServletException, IOException {
        String requestId = request.getHeader(HEADER_REQUEST_ID);
        if (requestId == null || requestId.isBlank()) {
            requestId = UUID.randomUUID().toString().replace("-", "").substring(0, 16);
        }

        MDC.put(MDC_REQUEST_ID_KEY, requestId);
        response.setHeader(HEADER_REQUEST_ID, requestId);
        try {
            filterChain.doFilter(request, response);
        } finally {
            MDC.remove(MDC_REQUEST_ID_KEY);
        }
    }
}
```

---

### 3.3 Shared gRPC Interceptors ([`harborline-common`](../../harborline-common))
In gRPC, HTTP headers do not automatically bridge to RPC calls. We introduce two reusable interceptors in `harborline-common`:

1. **`RequestIdClientInterceptor` (Used by callers, e.g. `harborline-api`):**
   * Grabs `MDC.get("requestId")`.
   * Attaches `Metadata.Key.of("x-request-id", ASCII_STRING_MARSHALLER)` to the outgoing gRPC call headers.
2. **`RequestIdServerInterceptor` (Used by callee microservices):**
   * Reads `x-request-id` from incoming gRPC `Metadata`.
   * Injects it into the receiving thread's SLF4J `MDC`.
   * Ensures seamless trace continuity across thread boundaries.

```java
public class RequestIdServerInterceptor implements ServerInterceptor {
    public static final Metadata.Key<String> REQUEST_ID_KEY =
        Metadata.Key.of("x-request-id", Metadata.ASCII_STRING_MARSHALLER);

    @Override
    public <ReqT, RespT> ServerCall.Listener<ReqT> interceptCall(
        ServerCall<ReqT, RespT> call, Metadata headers, ServerCallHandler<ReqT, RespT> next) {
        String reqId = headers.get(REQUEST_ID_KEY);
        if (reqId != null && !reqId.isBlank()) {
            MDC.put("requestId", reqId);
        }
        try {
            return next.startCall(call, headers);
        } finally {
            MDC.remove("requestId");
        }
    }
}
```

---

### 3.4 Asynchronous Messaging & Outbox Pattern ([`harborline-common-stateful`](../../harborline-common-stateful))
Asynchronous event publishing must not lose the trace:

1. **Outbox Schema Migration:**
   * Ensure `outbox` table contains a `request_id VARCHAR(64)` column.
2. **Outbox Publisher:**
   * When creating an `OutboxEvent`, automatically populate `request_id` from `MDC.get("requestId")`.
3. **Redis Stream Envelope:**
   * Include `requestId` in common event DTOs.
4. **Redis Stream Listeners:**
   * When a listener receives a Redis Stream message, the very first step before execution is:
     ```java
     String reqId = event.getRequestId();
     if (reqId != null) {
         MDC.put("requestId", reqId);
     }
     try {
         // Process event...
     } finally {
         MDC.remove("requestId");
     }
     ```

---

### 3.5 Logging Pattern & Grafana Loki Integration
Update the shared Logback logging pattern in [`harborline-parent/pom.xml`](../../harborline-parent/pom.xml) or default Spring Boot configuration:

```properties
logging.pattern.level=%5p [reqId=%X{requestId:-NONE}]
```

#### Example Output in Grafana Loki:
```text
2026-09-18 01:15:20 INFO [harborline-api] [reqId=c94c0519a71348da] REST: createShow received for creator 00000000-0001
2026-09-18 01:15:20 INFO [harborline-podcasts] [reqId=c94c0519a71348da] gRPC: creating show 'Tech Today'
2026-09-18 01:15:21 INFO [harborline-statistics] [reqId=c94c0519a71348da] Stream: recorded show creation metric in ClickHouse
```
A developer searching `{container=~".+"} |= "c94c0519a71348da"` in Grafana Loki instantly sees the complete chronological story of that single user action across all containers!

---

### 3.6 Frontend User Experience & Error Diagnostics
In [`harborline-web`](../../harborline-web) and [`harborline-publisher`](../../harborline-publisher):
* Add an Angular `HttpInterceptor` that records `event.headers.get('X-Request-ID')`.
* On any HTTP error (500, 503, 400), display the Reference ID directly in the toast:
  > **"Failed to upload media. Please try again. (Reference ID: `c94c0519a71348da`)"**
* When a user reports an issue, staff simply copy that Reference ID to find the root cause in Loki in 2 seconds.

---

## 4. Phased Implementation Roadmap

```mermaid
flowchart TD
    subgraph Step1["Step 1: Shared Common Foundation (harborline-common)"]
        S1["• Define CommonHeaders.REQUEST_ID = 'X-Request-ID'<br/>• Implement gRPC RequestIdClientInterceptor & ServerInterceptor<br/>• Add requestId to base event contracts"]
    end

    subgraph Step2["Step 2: Ingress & Edge Proxy (harborline-gateway)"]
        S2["• Configure OpenResty native $request_id<br/>• Inject X-Request-ID into upstream & response headers"]
    end

    subgraph Step3["Step 3: BFF & Microservices (Java 25 / Spring Boot)"]
        S3["• Add RequestIdFilter to harborline-api<br/>• Register gRPC Interceptors in all Spring microservices<br/>• Update Logback pattern to output [reqId=%X{requestId}]"]
    end

    subgraph Step4["Step 4: Outbox & Redis Streams (harborline-common-stateful)"]
        S4["• Propagate MDC to OutboxEvent.request_id<br/>• Extract requestId in all Redis Stream event listeners"]
    end

    subgraph Step5["Step 5: Frontend Error Toast Interceptor"]
        S5["• Intercept HTTP error responses in Angular<br/>• Display 'Reference ID: {requestId}' in error toasts"]
    end

    Step1 --> Step2 --> Step3 --> Step4 --> Step5
```

---

## 5. Verification & Testing Strategy

1. **Gateway Ingress Test:**
   * Run `curl -i -k https://harborline.local/health` &rarr; verify `X-Request-ID` header is returned (16-char hex).
   * Run `curl -i -k -H "X-Request-ID: custom-client-req-123" https://harborline.local/health` &rarr; verify `custom-client-req-123` is preserved.
2. **End-to-End Tracing Smoke Test:**
   * Trigger a show creation via `smoke-test-phase0.sh`.
   * Search Loki or Docker logs for the returned Request ID:
     ```bash
     docker logs harborline-api | grep "c94c0519a71348da"
     docker logs harborline-podcasts | grep "c94c0519a71348da"
     docker logs harborline-statistics | grep "c94c0519a71348da"
     ```
   * Confirm that all three containers output the exact same `reqId`.

---

## 6. Implementation & Verification Status

| Step | Component | Status | Details |
|---|---|---|---|
| **Step 1** | [`harborline-common`](../../harborline-common) | **Completed** | Added `REQUEST_ID_HEADER`, `MDC_REQUEST_ID_KEY`, `GRPC_REQUEST_ID_HEADER` to [`LoggingConstants`](../../harborline-common/src/main/java/online/harborline/common/logging/LoggingConstants.java); implemented [`RequestIdClientInterceptor`](../../harborline-common/src/main/java/online/harborline/common/grpc/interceptor/RequestIdClientInterceptor.java), [`RequestIdServerInterceptor`](../../harborline-common/src/main/java/online/harborline/common/grpc/interceptor/RequestIdServerInterceptor.java), [`CorrelationIdFilter`](../../harborline-common/src/main/java/online/harborline/common/logging/CorrelationIdFilter.java), and [`TracingAutoConfiguration`](../../harborline-common/src/main/java/online/harborline/common/logging/TracingAutoConfiguration.java). Tested with 56 unit tests. |
| **Step 2** | [`harborline-gateway`](../../harborline-gateway) | **Completed** | Configured OpenResty native `$request_id` mapping via `map $http_x_request_id $req_id` in [`nginx.conf`](../../harborline-gateway/nginx.conf). Configured `proxy_set_header X-Request-ID $req_id;`, `ngx.header["X-Request-ID"] = ngx.var.req_id;`, and CORS header exposure across all 5 virtual server blocks in [`gateway.conf`](../../harborline-gateway/conf.d/gateway.conf). |
| **Step 3** | [`harborline-api`](../../harborline-api) & Microservices | **Completed** | Integrated `TracingAutoConfiguration`, adjusted [`GatewaySecretFilter`](../../harborline-api/src/main/java/online/harborline/api/config/GatewaySecretFilter.java) to `Ordered.HIGHEST_PRECEDENCE + 10`, added [`TracingIntegrationTest`](../../harborline-api/src/test/java/online/harborline/api/config/TracingIntegrationTest.java) (passed), configured `LOGGING_PATTERN_LEVEL` in [`droplet-phase0/docker-compose.local.yml`](../../harborline-infrastructure/droplet-phase0/docker-compose.local.yml) and [`application.yaml`](../../harborline-api/src/main/resources/application.yaml). Verified test suites across `harborline-posts` (70/70 passed), `harborline-podcasts` (149/149 passed), `harborline-statistics` (31/31 passed). |
| **Step 4** | [`harborline-common-stateful`](../../harborline-common-stateful) | **Completed** | Propagated `requestId` through the Tiered Hybrid Transactional Outbox ([`TransactionalOutboxCoordinator`](../../harborline-common-stateful/src/main/java/online/harborline/common/stateful/messaging/outbox/TransactionalOutboxCoordinator.java), [`ChronicleOutboxPublisher`](../../harborline-common-stateful/src/main/java/online/harborline/common/stateful/messaging/outbox/ChronicleOutboxPublisher.java), and [`ChronicleOutboxFlusher`](../../harborline-common-stateful/src/main/java/online/harborline/common/stateful/messaging/outbox/ChronicleOutboxFlusher.java); replaced the earlier PostgreSQL `OutboxMessagePublisher`/`OutboxWorker` classes). |
| **Step 5** | Frontend & Smoke Suite | **Completed** | Updated [`jwt.interceptor.ts`](../../harborline-publisher/src/app/core/interceptors/jwt.interceptor.ts) in `harborline-publisher` to extract `X-Request-ID` and bind `error.requestId`. Added Section 8 Distributed Tracing validation to [`smoke-test-phase0.sh`](../../scripts/smoke-test-phase0.sh). Verified 34/34 smoke tests passed. |

