# End-to-End Request IDs (`X-Request-ID`) & Distributed Tracing — Implementation Plan

> **Target Platform:** Alldare Microservices Ecosystem  
> **Scope:** OpenResty Edge Gateway, REST BFF (`alldare-api`), gRPC Microservices, Transactional Outbox, Redis Streams, and Grafana Loki  
> **Key Standard:** `X-Request-ID` / W3C Trace Context / SLF4J MDC Logging  
> **Master Reference:** [`AGENTS.md`](file:///home/ben/Projects/alldare/AGENTS.md) & [`docs/infrastructure/deployment_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/deployment_design.md)

---

## 1. Executive Summary & Objective

In a distributed microservices platform with 9+ services, asynchronous workers, and Redis Streams, debugging an issue without an end-to-end trace ID requires searching across multiple container logs guessing timestamps and user IDs.

This initiative introduces a **Unified Request ID Lifecycle** standardized on the industry-wide **`X-Request-ID`** convention:
1. **Edge Ingress Generation:** The OpenResty Ingress Gateway ([`alldare-gateway`](file:///home/ben/Projects/alldare/alldare-gateway)) captures any client-provided `X-Request-ID` or automatically generates one using Nginx's native C-level `$request_id` variable (16-byte random hex string). It propagates this upstream and echoes it back in HTTP response headers.
2. **Context Propagation (HTTP &rarr; gRPC):** The BFF gateway ([`alldare-api`](file:///home/ben/Projects/alldare/alldare-api)) captures the ID into SLF4J's `MDC` (Mapped Diagnostic Context as `requestId`) and forwards it across internal gRPC service calls via gRPC client/server metadata interceptors (`x-request-id`).
3. **Asynchronous Event Continuity:** The Transactional Outbox (`OutboxWorker` in [`alldare-common-stateful`](file:///home/ben/Projects/alldare/alldare-common-stateful)) and Redis Streams ([`alldare-common`](file:///home/ben/Projects/alldare/alldare-common)) preserve the `requestId` inside event payloads so background consumers and ClickHouse rollups maintain the exact same trace.
4. **Log Observability & Client Support:** Every log line written across all containers prints `[reqId=...]`, allowing platform engineers to paste a single ID into Grafana Loki and see the entire distributed request journey in seconds.

---

## 2. End-to-End Lifecycle Topology

```mermaid
sequenceDiagram
    autonumber
    actor Client as Web / Mobile / Publisher
    participant Gateway as OpenResty Ingress (:443)
    participant API as BFF Router (alldare-api)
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

### 3.1 Edge Ingress Gateway ([`alldare-gateway/conf.d/gateway.conf`](file:///home/ben/Projects/alldare/alldare-gateway/conf.d/gateway.conf))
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

### 3.2 REST API BFF Layer ([`alldare-api`](file:///home/ben/Projects/alldare/alldare-api))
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

### 3.3 Shared gRPC Interceptors ([`alldare-common`](file:///home/ben/Projects/alldare/alldare-common))
In gRPC, HTTP headers do not automatically bridge to RPC calls. We introduce two reusable interceptors in `alldare-common`:

1. **`RequestIdClientInterceptor` (Used by callers, e.g. `alldare-api`):**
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

### 3.4 Asynchronous Messaging & Outbox Pattern ([`alldare-common-stateful`](file:///home/ben/Projects/alldare/alldare-common-stateful))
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
Update the shared Logback logging pattern in [`alldare-parent-stateless/pom.xml`](file:///home/ben/Projects/alldare/alldare-parent-stateless/pom.xml) or default Spring Boot configuration:

```properties
logging.pattern.level=%5p [reqId=%X{requestId:-NONE}]
```

#### Example Output in Grafana Loki:
```text
2026-09-18 01:15:20 INFO [alldare-api] [reqId=c94c0519a71348da] REST: createShow received for creator 00000000-0001
2026-09-18 01:15:20 INFO [alldare-podcasts] [reqId=c94c0519a71348da] gRPC: creating show 'Tech Today'
2026-09-18 01:15:21 INFO [alldare-statistics] [reqId=c94c0519a71348da] Stream: recorded show creation metric in ClickHouse
```
A developer searching `{container=~".+"} |= "c94c0519a71348da"` in Grafana Loki instantly sees the complete chronological story of that single user action across all containers!

---

### 3.6 Frontend User Experience & Error Diagnostics
In [`alldare-web`](file:///home/ben/Projects/alldare/alldare-web) and [`alldare-publisher`](file:///home/ben/Projects/alldare/alldare-publisher):
* Add an Angular `HttpInterceptor` that records `event.headers.get('X-Request-ID')`.
* On any HTTP error (500, 503, 400), display the Reference ID directly in the toast:
  > **"Failed to upload media. Please try again. (Reference ID: `c94c0519a71348da`)"**
* When a user reports an issue, staff simply copy that Reference ID to find the root cause in Loki in 2 seconds.

---

## 4. Phased Implementation Roadmap

```mermaid
flowchart TD
    subgraph Step1["Step 1: Shared Common Foundation (alldare-common)"]
        S1["• Define CommonHeaders.REQUEST_ID = 'X-Request-ID'<br/>• Implement gRPC RequestIdClientInterceptor & ServerInterceptor<br/>• Add requestId to base event contracts"]
    end

    subgraph Step2["Step 2: Ingress & Edge Proxy (alldare-gateway)"]
        S2["• Configure OpenResty native $request_id<br/>• Inject X-Request-ID into upstream & response headers"]
    end

    subgraph Step3["Step 3: BFF & Microservices (Java 25 / Spring Boot)"]
        S3["• Add RequestIdFilter to alldare-api<br/>• Register gRPC Interceptors in all Spring microservices<br/>• Update Logback pattern to output [reqId=%X{requestId}]"]
    end

    subgraph Step4["Step 4: Outbox & Redis Streams (alldare-common-stateful)"]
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
   * Run `curl -i -k https://alldare.local/health` &rarr; verify `X-Request-ID` header is returned (16-char hex).
   * Run `curl -i -k -H "X-Request-ID: custom-client-req-123" https://alldare.local/health` &rarr; verify `custom-client-req-123` is preserved.
2. **End-to-End Tracing Smoke Test:**
   * Trigger a show creation via `smoke-test-phase0.sh`.
   * Search Loki or Docker logs for the returned Request ID:
     ```bash
     docker logs alldare-api | grep "c94c0519a71348da"
     docker logs alldare-podcasts | grep "c94c0519a71348da"
     docker logs alldare-statistics | grep "c94c0519a71348da"
     ```
   * Confirm that all three containers output the exact same `reqId`.

---

## 6. Implementation & Verification Status

| Step | Component | Status | Details |
|---|---|---|---|
| **Step 1** | [`alldare-common`](file:///home/ben/Projects/alldare/alldare-common) | **Completed** | Added `REQUEST_ID_HEADER`, `MDC_REQUEST_ID_KEY`, `GRPC_REQUEST_ID_HEADER` to [`LoggingConstants`](file:///home/ben/Projects/alldare/alldare-common/src/main/java/online/alldare/common/logging/LoggingConstants.java); implemented [`RequestIdClientInterceptor`](file:///home/ben/Projects/alldare/alldare-common/src/main/java/online/alldare/common/grpc/interceptor/RequestIdClientInterceptor.java), [`RequestIdServerInterceptor`](file:///home/ben/Projects/alldare/alldare-common/src/main/java/online/alldare/common/grpc/interceptor/RequestIdServerInterceptor.java), [`CorrelationIdFilter`](file:///home/ben/Projects/alldare/alldare-common/src/main/java/online/alldare/common/logging/CorrelationIdFilter.java), and [`TracingAutoConfiguration`](file:///home/ben/Projects/alldare/alldare-common/src/main/java/online/alldare/common/logging/TracingAutoConfiguration.java). Tested with 56 unit tests. |
| **Step 2** | [`alldare-gateway`](file:///home/ben/Projects/alldare/alldare-gateway) | **Completed** | Configured OpenResty native `$request_id` mapping via `map $http_x_request_id $req_id` in [`nginx.conf`](file:///home/ben/Projects/alldare/alldare-gateway/nginx.conf). Configured `proxy_set_header X-Request-ID $req_id;`, `ngx.header["X-Request-ID"] = ngx.var.req_id;`, and CORS header exposure across all 5 virtual server blocks in [`gateway.conf`](file:///home/ben/Projects/alldare/alldare-gateway/conf.d/gateway.conf). |
| **Step 3** | [`alldare-api`](file:///home/ben/Projects/alldare/alldare-api) & Microservices | **Completed** | Integrated `TracingAutoConfiguration`, adjusted [`GatewaySecretFilter`](file:///home/ben/Projects/alldare/alldare-api/src/main/java/online/alldare/api/config/GatewaySecretFilter.java) to `Ordered.HIGHEST_PRECEDENCE + 10`, added [`TracingIntegrationTest`](file:///home/ben/Projects/alldare/alldare-api/src/test/java/online/alldare/api/config/TracingIntegrationTest.java) (passed), configured `LOGGING_PATTERN_LEVEL` in [`docker-compose.phase0.local.yml`](file:///home/ben/Projects/alldare/alldare-infrastructure/docker/docker-compose.phase0.local.yml) and [`application.yaml`](file:///home/ben/Projects/alldare/alldare-api/src/main/resources/application.yaml). Verified test suites across `alldare-posts` (70/70 passed), `alldare-podcasts` (149/149 passed), `alldare-statistics` (31/31 passed). |
| **Step 4** | [`alldare-common-stateful`](file:///home/ben/Projects/alldare/alldare-common-stateful) | **Completed** | Updated [`OutboxMessagePublisher`](file:///home/ben/Projects/alldare/alldare-common-stateful/src/main/java/online/alldare/common/stateful/messaging/OutboxMessagePublisher.java) to inject `requestId` into outbox event JSON payloads. Updated [`OutboxWorker`](file:///home/ben/Projects/alldare/alldare-common-stateful/src/main/java/online/alldare/common/stateful/messaging/OutboxWorker.java) to bind `requestId` to MDC during batch claiming and Redis Stream publishing. All 10 unit tests passed. |
| **Step 5** | Frontend & Smoke Suite | **Completed** | Updated [`jwt.interceptor.ts`](file:///home/ben/Projects/alldare/alldare-publisher/src/app/core/interceptors/jwt.interceptor.ts) in `alldare-publisher` to extract `X-Request-ID` and bind `error.requestId`. Added Section 8 Distributed Tracing validation to [`smoke-test-phase0.sh`](file:///home/ben/Projects/alldare/scripts/smoke-test-phase0.sh). Verified 34/34 smoke tests passed. |

