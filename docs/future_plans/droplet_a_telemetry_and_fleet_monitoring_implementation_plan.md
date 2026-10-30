# Droplet A Telemetry, Fleet Health Probing & Analytics Aggregation — Future Implementation Plan

> **Classification:** Platform Observability, Infrastructure Engineering & Admin Control Plane  
> **Target Scope:** Cross-Droplet Telemetry (Droplet A $\rightarrow$ Droplet B VPC), Live Health Probing, ClickHouse Analytics Ingestion, and Remote Container Log Aggregation  
> **Master References:** [`docs/infrastructure/admin_droplet_infrastructure_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/admin_droplet_infrastructure_design.md), [`docs/architecture/request_id_distributed_tracing_plan.md`](file:///home/ben/Projects/alldare/docs/architecture/request_id_distributed_tracing_plan.md), & [`AGENTS.md`](file:///home/ben/Projects/alldare/AGENTS.md)

---

## 1. Executive Summary & Problem Statement

Currently, the Staff Admin Dashboard ([`alldare-admin-ui`](file:///home/ben/Projects/alldare/alldare-admin-ui)) and BFF ([`alldare-admin-api`](file:///home/ben/Projects/alldare/alldare-admin-api)) successfully probe the stateful [`alldare-admin`](file:///home/ben/Projects/alldare/alldare-admin) engine live via gRPC. However:
1. **Static Health Entries**: Operational statuses for Droplet A services (`alldare-auth`, `alldare-posts`, `alldare-media`, `postgresql`, `unleash`) are currently returned as mock/static DTO entries in [`AdminSystemController.java`](file:///home/ben/Projects/alldare/alldare-admin-api/src/main/java/online/alldare/admin/controller/AdminSystemController.java).
2. **Missing Analytics Link**: High-volume engagement telemetry (watch time, verified 3s views, DAU, retention) processed by [`alldare-statistics`](file:///home/ben/Projects/alldare/alldare-statistics) in ClickHouse is not yet exposed or aggregated into the Admin Dashboard.
3. **Multi-Droplet Log Boundary**: In a production dual-droplet deployment, Droplet B's Dozzle instance cannot view Droplet A's container logs without a cross-node proxy or log shipping pipeline.

This plan details the phased architectural roadmap to turn the Admin Control Plane into a live, production-grade telemetry hub.

---

## 2. End-to-End Architecture

```mermaid
flowchart TD
    subgraph DropletA["Droplet A: Platform & Compute Node (Public Ingress)"]
        subgraph CoreMesh["Core Java Microservices"]
            AUTH["alldare-auth (:9090)"]
            POSTS["alldare-posts (:9080)"]
            MEDIA["alldare-media (:9081)"]
            STATS["alldare-statistics (:9084)"]
        end

        subgraph DataA["Droplet A Data Layer"]
            VK["Valkey Streams (:6379)"]
            CH["ClickHouse OLAP (:8123)"]
        end

        SOCK_PROXY["docker-socket-proxy (mTLS / VPC :2375)"]
    end

    subgraph DropletB["Droplet B: Isolated Admin Node (Zero Public Ingress)"]
        ADMIN_GW["alldare-admin-gateway (:3000)"]
        ADMIN_BFF["alldare-admin-api (:8095)"]
        ADMIN_UI["alldare-admin-ui (:3001)"]
        DOZZLE["Dozzle Multi-Host Log Streamer (:8080)"]
    end

    subgraph CloudStores["Managed Cloud Infrastructure"]
        PG["DO Managed PostgreSQL 16"]
    end

    CoreMesh -->|Events| VK
    VK -->|Consumers| STATS
    STATS -->|Batch Inserts| CH

    ADMIN_UI -->|Single Origin :3000| ADMIN_GW
    ADMIN_GW -->|/logs/| DOZZLE
    ADMIN_GW -->|/api/| ADMIN_BFF

    ADMIN_BFF -->|Phase 1: Async gRPC Health Checks| CoreMesh
    ADMIN_BFF -->|Phase 1: JDBC Connection Test| PG
    ADMIN_BFF -->|Phase 2: Analytics Query gRPC / JDBC| STATS
    DOZZLE -.->|Phase 3: VPC Docker Events| SOCK_PROXY
```

---

## 3. Phased Implementation Roadmap

### Phase 1: Real-Time Fleet Probing Engine (`alldare-admin-api`)

Replace static DTO placeholders in [`AdminSystemController.java`](file:///home/ben/Projects/alldare/alldare-admin-api/src/main/java/online/alldare/admin/controller/AdminSystemController.java) with real, asynchronous, non-blocking probes.

#### 1.1 gRPC Health Checking Protocol
* Implement standard gRPC health checks or lightweight service calls across configured stubs:
  - `alldare-admin` (`static://localhost:9095`) — *Already live*
  - `alldare-auth` (`GRPC_CLIENT_AUTH_ADDRESS: static://auth:9090`)
  - `alldare-posts` (`GRPC_CLIENT_POSTS_ADDRESS: static://posts:9080`)
  - `alldare-media` (`GRPC_CLIENT_MEDIA_ADDRESS: static://media:9081`)
  - `alldare-statistics` (`GRPC_CLIENT_STATISTICS_ADDRESS: static://statistics:9084`)
* **Fail-Fast Safety**: Enforce a strict `withDeadlineAfter(500, TimeUnit.MILLISECONDS)` per probe.

#### 1.2 TCP & HTTP Probing for Infrastructure Services
* Create a dedicated `InfrastructureProbeService`:
  - **PostgreSQL 16**: Ping via `HikariCP` lightweight validation query (`SELECT 1`).
  - **Unleash**: HTTP `GET /health` with a 500ms connection timeout.
  - **Dozzle**: HTTP `GET /healthz`.
  - **Tailscale**: Check local `tailscaled` socket or status.

#### 1.3 Asynchronous Execution & Caching
* Probing 10 services sequentially on every HTTP request creates latency and thundering-herd issues.
* **Architecture Pattern**:
  - Run probes in parallel using Java 25 Virtual Threads (`CompletableFuture.allOf(...)` or `StructuredTaskScope`).
  - Cache results in a Caffeine cache with a **5-second TTL**.
  - Cache hits return instantly ($< 5\text{ms}$); background flushes refresh the status without blocking the UI.

---

### Phase 2: Platform Analytics Ingestion & Business Telemetry

Surface ClickHouse and Stripe monetization telemetry on Droplet B without coupling the UI directly to analytical databases.

#### 2.1 Backend: gRPC Analytics Gateway in `alldare-statistics`
* Expand [`StatisticsGrpcService.java`](file:///home/ben/Projects/alldare/alldare-statistics/src/main/java/online/alldare/statistics/service/StatisticsGrpcService.java) to expose platform-wide rollups:
  - `GetPlatformOverview(OverviewRequest) -> OverviewResponse`:
    - Daily Active Users (`DAU`) & Monthly Active Users (`MAU`).
    - Total verified views (3-second duration validated) today vs. 7-day average.
    - Total watch-time hours streamed.
    - Top 5 trending hashtags and creator handles.
* Inject `StatisticsServiceBlockingStub` into `alldare-admin-api`.
* Expose REST endpoint in `alldare-admin-api`: `GET /api/v1/admin/analytics/overview`.

#### 2.2 Frontend: Business Metrics & Charts in `alldare-admin-ui`
* Create `AnalyticsService` in `alldare-admin-ui` to consume `/api/v1/admin/analytics/overview`.
* Add an **Analytics & Monetization Overview** panel to the dashboard:
  - Metric cards: Verified Views Today, Watch Time (Hours), Active Creators, Active Subscribers.
  - Subscription Tier Split: Visual breakdown (`Free` vs `Alldare+` vs `Creator Pro`).
  - Trend Sparklines using SVG or lightweight chart primitives.

---

### Phase 3: Cross-Droplet Remote Container Log Aggregation

Enable staff on Droplet B to stream live logs from Droplet A's containers over the private VPC.

#### Approach A: Multi-Host Dozzle with `docker-socket-proxy` (Recommended for Phase 1/2)
* **On Droplet A**:
  - Deploy `tecnativa/docker-socket-proxy` bound **strictly to the VPC private IP** (`10.106.0.2:2375`).
  - Grant read-only access to `/containers`, `/events`, and `/logs`.
* **On Droplet B**:
  - Configure Dozzle in multi-host mode in [`docker-compose.droplet-b-admin`](file:///home/ben/Projects/alldare/alldare-infrastructure/droplet-b-admin/docker-compose.yml):
    ```yaml
    environment:
      - DOZZLE_REMOTE_HOST=tcp://10.106.0.2:2375
    ```
  - Dozzle displays containers from both Droplet A (Platform) and Droplet B (Admin) in a single unified dropdown at `/logs/`.

#### Approach B: Centralized Log Shipping (Grafana Loki + Promtail) (Future Hyper-Scale)
* Promtail agent deployed on Droplet A streams container logs to Grafana Loki on Droplet B over VPC.
* Preserves end-to-end `[reqId=...]` indexing for cross-service search queries.

---

### Phase 4: Local Orchestration & Multi-Droplet Simulation

Provide local development tooling so platform engineers can boot Droplet A and Droplet B simultaneously on a single workstation for integration testing.

* **Split Compose Profiles**:
  - `./scripts/start-droplet-b.sh`: Boots administrative enclave (ports 3000, 8095, 9095, 4242).
  - `./scripts/start-platform-mesh.sh`: Boots Droplet A core mesh (`alldare-auth`, `alldare-posts`, `alldare-statistics`, `clickhouse`).
  - Bridge network configuration connecting both Docker compose networks locally (`alldare-network`).

---

## 4. Verification & Testing Protocol

| Verification Stage | Command / Test Target | Success Criteria |
| :--- | :--- | :--- |
| **Unit Testing** | `mvn test` in `alldare-admin-api` | 100% test pass rate, $\ge 80\%$ JaCoCo coverage, 0 Checkstyle violations. |
| **Parallel Probing Speed** | `curl -w "%{time_total}\n" http://localhost:3000/api/v1/admin/system/status` | Cached latency $< 15\text{ms}$; cache miss $< 600\text{ms}$ with 10 parallel probes. |
| **Fault Injection** | Stop one service: `docker stop alldare-posts-local` | Endpoint returns `HTTP 200 OK` with overall status `DEGRADED`; `alldare-posts` marked `DOWN`. |
| **Analytics Accuracy** | Compare ClickHouse direct query vs. `alldare-admin-api` response | Verified view counts match ClickHouse `post_views` table exactly. |
| **Log Streaming** | Open `http://localhost:3000/logs/` | Dropdown lists Droplet A microservices and streams live output without dropped connections. |

---

## 5. Artifacts & Deliverables Summary

1. `alldare-admin-api`:
   - `InfrastructureProbeService.java`: Parallel non-blocking socket/HTTP probes with Caffeine caching.
   - `GrpcHealthProbeService.java`: Generic gRPC channel probing with deadlines.
   - `AdminAnalyticsController.java`: Aggregates ClickHouse telemetry via `alldare-statistics`.
2. `alldare-statistics`:
   - Protobuf contract extension for `OverviewResponse` in `alldare-common`.
   - Implementation of aggregated platform metrics in `StatisticsGrpcService.java`.
3. `alldare-admin-ui`:
   - `AnalyticsComponent` & dashboard analytics cards.
   - Live socket connectivity indicators in the Fleet Health Grid.
4. `alldare-infrastructure`:
   - `docker-socket-proxy` VPC configuration for remote Dozzle log streaming.
   - Local multi-droplet launch helper scripts.
