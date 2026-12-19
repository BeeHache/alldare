# Alldare Platform 🚀

Alldare is a high-performance, event-driven microservices platform for media content management. The platform is designed around a **"No-Proxy" media strategy**—ensuring media bytes flow directly between clients and object storage/CDNs, bypassing application servers entirely.

This repository serves as the parent coordination space for the Alldare workspace.

---

## 📐 Platform Architecture

```mermaid
graph TD
    %% Clients & Actors
    Web[alldare-web <br/> Angular Web UI]
    Mobile[alldare-mobile <br/> Kotlin Multiplatform App]
    S3[(Object Storage <br/> MinIO/Spaces)]
    CDN([Content Delivery <br/> Network])

    %% Gateway & Auth
    Web -->|API Requests| Gateway[alldare-gateway / <br/> Ingress Proxy]
    Mobile -->|API Requests| Gateway
    Gateway -->|JWT Validation| Auth[alldare-auth]
    
    subgraph Core Services
        Gateway --> Posts[alldare-posts]
        Gateway --> Comments[alldare-comments]
        Gateway --> Profiles[alldare-profiles]
        Gateway --> Media[alldare-media]
        Gateway --> Feeds[alldare-feeds]
        Gateway --> Stats[alldare-statistics]
    end

    %% Persistence
    Auth --> AuthDB[(PostgreSQL <br/> alldare_auth)]
    Posts --> PostsDB[(PostgreSQL <br/> alldare_posts)]
    Comments --> CommentsDB[(PostgreSQL <br/> alldare_comments)]
    Profiles --> ProfilesDB[(PostgreSQL <br/> alldare_profiles)]
    Media --> MediaDB[(PostgreSQL <br/> alldare_media)]
    Stats --> StatsDB[(PostgreSQL <br/> alldare_statistics)]

    %% Event Backbone
    Valkey[("Apache Kvrocks / Valkey 8.0 <br/> Streams & Sorted Sets")]
    Posts -->|Chronicle L1 Outbox| Valkey
    Comments -->|Chronicle L1 Outbox| Valkey
    Profiles -->|Chronicle L1 Outbox| Valkey
    Valkey -->|Process Timelines| Feeds
    Valkey -->|Process Metrics| Stats

    %% Media Strategy (Golden Rule: No Proxying)
    Media -.->|1. Presigned URLs Handshake| S3
    Web -.->|2. Direct Upload| S3
    Mobile -.->|2. Direct Upload| S3
    CDN --> S3
    Web -->|3. Direct Download| CDN
    Mobile -->|3. Direct Download| CDN

    %% Styling
    classDef database fill:#f9f,stroke:#333,stroke-width:2px;
    classDef storage fill:#fff,stroke:#333,stroke-width:2px,stroke-dasharray: 5 5;
    classDef client fill:#bbf,stroke:#333,stroke-width:2px;
    class AuthDB,PostsDB,CommentsDB,ProfilesDB,MediaDB,StatsDB database;
    class S3 storage;
    class Web,Mobile client;
```

---

## 📦 Workspace Ecosystem

The Alldare platform is split across specialized repositories:

### Shared Foundations & Parent POMs
*   **[alldare-parent-stateless](alldare-parent-stateless)**: Base Maven parent POM (Java 25 / Spring Boot 4.x, $\ge 80\%$ JaCoCo guardrail).
*   **[alldare-parent](alldare-parent)**: Stateful Maven parent POM inheriting from `alldare-parent-stateless` (PostgreSQL, JPA, Flyway, Testcontainers).
*   **[alldare-common](alldare-common)**: Shared stateless library containing enums, DTOs, protobuf contracts, and centralized `StreamKeys`.
*   **[alldare-common-stateful](alldare-common-stateful)**: Shared stateful library providing `BaseEntity`, the Chronicle Queue L1 transactional outbox (`ChronicleOutboxPublisher`, `ChronicleOutboxFlusher`), and Valkey GLIDE configuration.

### Edge Proxies & API Gateways (BFF)
*   **[alldare-gateway](alldare-gateway)**: Public OpenResty edge ingress proxy (CORS, rate limiting, SSL termination, VPC `:9100` metrics proxy).
*   **[alldare-admin-gateway](alldare-admin-gateway)**: Isolated Droplet B OpenResty edge proxy unifying `/`, `/api/`, `/logs/`, and `/flags/`.
*   **[alldare-api](alldare-api)**: Public Backend-For-Frontend (BFF) translating REST calls downstream to microservices via gRPC.
*   **[alldare-admin-api](alldare-admin-api)**: Stateless Staff Admin BFF (`:8095`) routing back-office REST queries via gRPC.

### Core Backend Services (Spring Boot 4.x / Java 25)
*   **[alldare-auth](alldare-auth)**: Identity provider using Spring Authorization Server (OAuth2/OIDC, JWKS, Social SSO).
*   **[alldare-admin](alldare-admin)**: Stateful staff operations and audit trail microservice (`:8094` HTTP / `:9095` gRPC).
*   **[alldare-posts](alldare-posts)**: Manages post lifecycles, content discovery, and hashtags.
*   **[alldare-comments](alldare-comments)**: Manages hierarchical threaded comments and replies.
*   **[alldare-feeds](alldare-feeds)**: Orchestrates personalized subscription feeds via Apache Kvrocks / Valkey 8.0.
*   **[alldare-profiles](alldare-profiles)**: Manages user avatars, bio data, display names, and social graphs.
*   **[alldare-media](alldare-media)**: Gatekeeper for secure S3 presigned URLs, Media Library metadata, and transcoding queues.
*   **[alldare-podcasts](alldare-podcasts)**: Open RSS 2.0 / Atom 1.0 syndication and Strategy B chunked MP3 streaming proxy.
*   **[alldare-notifications](alldare-notifications)**: Stateless SSE and push alert routing engine (`:8088`).
*   **[alldare-statistics](alldare-statistics)**: Async analytics processing and ClickHouse watch-time telemetry.
*   **[alldare-financial](alldare-financial)**: Subscription billing engine via Stripe Checkout / Customer Portal (`:8087` HTTP / `:9087` gRPC).
*   **[alldare-ads](alldare-ads)**: Contextual ad gateway and auction engine (`:8085` HTTP / `:9085` gRPC).

### Frontends & Apps
*   **[alldare-web](alldare-web)**: Main Angular social platform SPA.
*   **[alldare-publisher](alldare-publisher)**: Dedicated Angular podcast & vodcast creator publishing studio SPA.
*   **[alldare-admin-ui](alldare-admin-ui)**: Standalone Angular staff operations dashboard SPA (Droplet B).
*   **[alldare-design-system](alldare-design-system)**: Shared UX tokens, components, and iconography.
*   **[alldare-mobile](alldare-mobile)**: Native mobile app built using a **Kotlin Multiplatform (KMP)** shared-logic architecture.

### Infrastructure & Developer Tools
*   **[alldare-infrastructure](alldare-infrastructure)**: Local development environment stack (Docker Compose, databases, MinIO seed data).
*   **[android-emulator](android-emulator)**: Standalone containerized Android emulator for headless testing and VNC visualization.

---

## 🛡️ Core Golden Rules

1.  **No Proxying:** Media bytes NEVER pass through application servers. Clients upload directly to S3 and download from the CDN.
2.  **Statelessness:** Services rely entirely on JWT validation; no session state is stored in the application layer.
3.  **Event-Driven:** Business logic side-effects (e.g. feed generation, analytics) are written to a Chronicle Queue L1 transactional outbox and flushed asynchronously to Apache Kvrocks / Valkey Streams via Valkey GLIDE.
4.  **UTC Standards:** All timestamps use `java.time.Instant` in Java and `TIMESTAMP WITH TIME ZONE` in PostgreSQL.

---

## 🚀 Getting Started

### Workspace Setup
A bootstrap script is included to automatically configure your local workspace by cloning all missing repositories:

```bash
./setup-workspace.sh
```

### Unified Platform CLI (`./alldare`)
All local, cloud, testing, mobile, and multi-repository workflows can be orchestrated via the central `./alldare` CLI:

```bash
# Display help and command domains
./alldare --help

# Local infrastructure & developer stacks
./alldare local infra start       # Start PostgreSQL 16, MinIO, Valkey, MailHog
./alldare local droplet-b start   # Start staff admin enclave (Unleash, Admin UI/API)
./alldare local phase0 start      # Start local creator studio stack
./alldare local status            # Show running platform containers

# Cloud staging & production
./alldare staging status          # Show ephemeral staging droplet state
./alldare staging up --all        # Launch ephemeral staging droplets
./alldare prod status             # Production operational dashboard
./alldare prod deploy             # Deploy latest release with pre-deploy backup

# Testing & Parity
./alldare test smoke              # Phase 0 34-step smoke test suite
./alldare test staging            # Staging verification suite (11 suites / 45 tests)
./alldare test parity             # Route contract parity check (Java vs TS)

# Mobile Development
./alldare mobile emulator         # Locate and boot native Android emulator
./alldare mobile build            # Compile KMP Android APK
./alldare mobile deploy           # Install APK to emulator/device
```

### Local Services Stack
1. Ensure Docker is running.
2. Start the simulated cloud infrastructure layer (PostgreSQL 16, MinIO S3, Spaces CDN, DNS, WireMock SMS mock, Alertmanager, Prometheus):
   ```bash
   ./alldare local infra start
   # or legacy root wrapper: ./start-local-infrastructure.sh
   ```
   Or probe its health and running status at any time:
   ```bash
   ./alldare local infra status
   # or legacy root wrapper: ./start-local-infrastructure.sh --status
   ```
3. Boot the platform application stack (e.g. Droplet Phase 0):
   ```bash
   ./alldare local phase0 start
   ```
4. Run Maven tests from the root parent or individual service folders to verify compilation.
