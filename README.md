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
    Redis[(Redis <br/> Streams & Sorted Sets)]
    Posts -->|Event Stream| Redis
    Comments -->|Event Stream| Redis
    Profiles -->|Event Stream| Redis
    Redis -->|Process Timelines| Feeds
    Redis -->|Process Metrics| Stats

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

### Core Backend Services (Spring Boot / Java 25)
*   **[alldare-parent](file:///home/ben/Projects/alldare/alldare-parent)**: The parent Maven coordination POM.
*   **[alldare-common](file:///home/ben/Projects/alldare/alldare-common)**: Shared library containing enums, DTOs, and messaging event contracts.
*   **[alldare-auth](file:///home/ben/Projects/alldare/alldare-auth)**: Identity provider using Spring Authorization Server (OAuth2/OIDC).
*   **[alldare-posts](file:///home/ben/Projects/alldare/alldare-posts)**: Manages post lifecycles, content discovery, and hashtags.
*   **[alldare-comments](file:///home/ben/Projects/alldare/alldare-comments)**: Manages hierarchical threaded comments and replies.
*   **[alldare-feeds](file:///home/ben/Projects/alldare/alldare-feeds)**: Orchestrates personalized subscription feeds using Redis Sorted Sets.
*   **[alldare-profiles](file:///home/ben/Projects/alldare/alldare-profiles)**: Manages user avatars, bio data, and display names.
*   **[alldare-media](file:///home/ben/Projects/alldare/alldare-media)**: Gatekeeper for secure S3 presigned URLs.
*   **[alldare-statistics](file:///home/ben/Projects/alldare/alldare-statistics)**: Collects analytics and post engagement metrics.

### Frontends & Apps
*   **[alldare-web](file:///home/ben/Projects/alldare/alldare-web)**: Web application interface.
*   **[alldare-mobile](file:///home/ben/Projects/alldare/alldare-mobile)**: Native mobile app built using a **Kotlin Multiplatform (KMP)** shared-logic architecture.

### Infrastructure & Developer Tools
*   **[alldare-infrastructure](file:///home/ben/Projects/alldare/alldare-infrastructure)**: Local development environment stack (Docker Compose, databases, MinIO seed data).
*   **[android-emulator](file:///home/ben/Projects/alldare/android-emulator)**: Standalone containerized Android emulator for headless testing and VNC visualization.

---

## 🛡️ Core Golden Rules

1.  **No Proxying:** Media bytes NEVER pass through application servers. Clients upload directly to S3 and download from the CDN.
2.  **Statelessness:** Services rely entirely on JWT validation; no session state is stored in the application layer.
3.  **Event-Driven:** Business logic side-effects (e.g. feed generation, analytics) are dispatched asynchronously via Redis Streams.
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
./alldare test staging            # Staging 31-step verification suite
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
