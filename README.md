# Harborline Platform 🚀

Harborline is a high-performance, event-driven microservices platform for media content management. The platform is designed around a **"No-Proxy" media strategy**—ensuring media bytes flow directly between clients and object storage/CDNs, bypassing application servers entirely.

This repository serves as the parent coordination space for the Harborline workspace.

---

## 📐 Platform Architecture

```mermaid
graph TD
    %% Clients & Actors
    Web[harborline-web <br/> Angular Web UI]
    Mobile[harborline-mobile <br/> Kotlin Multiplatform App]
    S3[(Object Storage <br/> MinIO/Spaces)]
    CDN([Content Delivery <br/> Network])

    %% Gateway & Auth
    Web -->|API Requests| Gateway[harborline-gateway / <br/> Ingress Proxy]
    Mobile -->|API Requests| Gateway
    Gateway -->|JWT Validation| Auth[harborline-auth]
    
    subgraph Core Services
        Gateway --> Posts[harborline-posts]
        Gateway --> Comments[harborline-comments]
        Gateway --> Profiles[harborline-profiles]
        Gateway --> Media[harborline-media]
        Gateway --> Feeds[harborline-feeds]
        Gateway --> Stats[harborline-statistics]
    end

    %% Persistence
    Auth --> AuthDB[(PostgreSQL <br/> harborline_auth)]
    Posts --> PostsDB[(PostgreSQL <br/> harborline_posts)]
    Comments --> CommentsDB[(PostgreSQL <br/> harborline_comments)]
    Profiles --> ProfilesDB[(PostgreSQL <br/> harborline_profiles)]
    Media --> MediaDB[(PostgreSQL <br/> harborline_media)]
    Stats --> StatsDB[(PostgreSQL <br/> harborline_statistics)]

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

The Harborline platform is split across specialized repositories:

### Shared Foundations & Parent POMs
*   **[harborline-parent](harborline-parent)**: Base Maven parent POM (Java 25 / Spring Boot 4.x, $\ge 80\%$ JaCoCo guardrail).
*   **[harborline-parent-stateful](harborline-parent-stateful)**: Stateful Maven parent POM inheriting from `harborline-parent` (PostgreSQL, JPA, Flyway, Testcontainers).
*   **[harborline-common](harborline-common)**: Shared stateless library containing enums, DTOs, protobuf contracts, and centralized `StreamKeys`.
*   **[harborline-common-stateful](harborline-common-stateful)**: Shared stateful library providing `BaseEntity`, the Chronicle Queue L1 transactional outbox (`ChronicleOutboxPublisher`, `ChronicleOutboxFlusher`), and Valkey GLIDE configuration.

### Edge Proxies & API Gateways (BFF)
*   **[harborline-gateway](harborline-gateway)**: Public OpenResty edge ingress proxy (CORS, rate limiting, SSL termination, VPC `:9100` metrics proxy).
*   **[harborline-admin-gateway](harborline-admin-gateway)**: Isolated Droplet B OpenResty edge proxy unifying `/`, `/api/`, `/logs/`, and `/flags/`.
*   **[harborline-api](harborline-api)**: Public Backend-For-Frontend (BFF) translating REST calls downstream to microservices via gRPC.
*   **[harborline-admin-api](harborline-admin-api)**: Stateless Staff Admin BFF (`:8095`) routing back-office REST queries via gRPC.

### Core Backend Services (Spring Boot 4.x / Java 25)
*   **[harborline-auth](harborline-auth)**: Identity provider using Spring Authorization Server (OAuth2/OIDC, JWKS, Social SSO).
*   **[harborline-admin](harborline-admin)**: Stateful staff operations and audit trail microservice (`:8094` HTTP / `:9095` gRPC).
*   **[harborline-posts](harborline-posts)**: Manages post lifecycles, content discovery, and hashtags.
*   **[harborline-comments](harborline-comments)**: Manages hierarchical threaded comments and replies.
*   **[harborline-feeds](harborline-feeds)**: Orchestrates personalized subscription feeds via Apache Kvrocks / Valkey 8.0.
*   **[harborline-profiles](harborline-profiles)**: Manages user avatars, bio data, display names, and social graphs.
*   **[harborline-media](harborline-media)**: Gatekeeper for secure S3 presigned URLs, Media Library metadata, and transcoding queues.
*   **[harborline-podcasts](harborline-podcasts)**: Open RSS 2.0 / Atom 1.0 syndication and Strategy B chunked MP3 streaming proxy.
*   **[harborline-notifications](harborline-notifications)**: Stateless SSE and push alert routing engine (`:8088`).
*   **[harborline-statistics](harborline-statistics)**: Async analytics processing and ClickHouse watch-time telemetry.
*   **[harborline-financial](harborline-financial)**: Subscription billing engine via Stripe Checkout / Customer Portal (`:8087` HTTP / `:9087` gRPC).
*   **[harborline-ads](harborline-ads)**: Contextual ad gateway and auction engine (`:8085` HTTP / `:9085` gRPC).

### Frontends & Apps
*   **[harborline-web](harborline-web)**: Main Angular social platform SPA.
*   **[harborline-publisher](harborline-publisher)**: Dedicated Angular podcast & vodcast creator publishing studio SPA.
*   **[harborline-admin-ui](harborline-admin-ui)**: Standalone Angular staff operations dashboard SPA (Droplet B).
*   **[harborline-design-system](harborline-design-system)**: Shared UX tokens, components, and iconography.
*   **[harborline-mobile](harborline-mobile)**: Native mobile app built using a **Kotlin Multiplatform (KMP)** shared-logic architecture.

### Infrastructure & Developer Tools
*   **[harborline-infrastructure](harborline-infrastructure)**: Local development environment stack (Docker Compose, databases, MinIO seed data).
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

### Unified Platform CLI (`./harborline`)
All local, cloud, testing, mobile, and multi-repository workflows can be orchestrated via the central `./harborline` CLI:

```bash
# Display help and command domains
./harborline --help

# Local infrastructure & developer stacks
./harborline local infra start       # Start PostgreSQL 16, MinIO, Valkey, MailHog
./harborline local droplet-b start   # Start staff admin enclave (Unleash, Admin UI/API)
./harborline local phase0 start      # Start local creator studio stack
./harborline local status            # Show running platform containers

# Cloud staging & production
./harborline staging status          # Show ephemeral staging droplet state
./harborline staging up --all        # Launch ephemeral staging droplets
./harborline prod status             # Production operational dashboard
./harborline prod deploy             # Deploy latest release with pre-deploy backup

# Testing & Parity
./harborline test smoke              # Phase 0 34-step smoke test suite
./harborline test staging            # Staging verification suite (11 suites / 45 tests)
./harborline test parity             # Route contract parity check (Java vs TS)

# Mobile Development
./harborline mobile emulator         # Locate and boot native Android emulator
./harborline mobile build            # Compile KMP Android APK
./harborline mobile deploy           # Install APK to emulator/device
```

### Local Services Stack
1. Ensure Docker is running.
2. Start the simulated cloud infrastructure layer (PostgreSQL 16, MinIO S3, Spaces CDN, DNS, WireMock SMS mock, Alertmanager, Prometheus):
   ```bash
   ./harborline local infra start
   # or legacy root wrapper: ./start-local-infrastructure.sh
   ```
   Or probe its health and running status at any time:
   ```bash
   ./harborline local infra status
   # or legacy root wrapper: ./start-local-infrastructure.sh --status
   ```
3. Boot the platform application stack (e.g. Droplet Phase 0):
   ```bash
   ./harborline local phase0 start
   ```
4. Run Maven tests from the root parent or individual service folders to verify compilation.
