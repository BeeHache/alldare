# Alldare Platform 🚀

Alldare is a high-performance, event-driven microservices platform for media content management. The platform is designed around a **"No-Proxy" media strategy**—ensuring media bytes flow directly between clients and object storage/CDNs, bypassing application servers entirely.

This repository serves as the parent coordination space for the Alldare workspace.

---

## 📐 Platform Architecture

```mermaid
graph TD
    %% Actors
    User((User/Client))
    S3[(Object Storage <br/> MinIO/Spaces)]
    CDN([Content Delivery <br/> Network])

    %% Gateway & Auth
    User -->|API Requests| Gateway[alldare-gateway]
    Gateway -->|JWT Validation| Auth[alldare-auth]
    
    subgraph Core Services
        Gateway --> Posts[alldare-posts]
        Gateway --> Media[alldare-media]
    end

    %% Persistence
    Auth --> AuthDB[(PostgreSQL <br/> alldare_auth)]
    Posts --> PostsDB[(PostgreSQL <br/> alldare_posts)]
    Media --> MediaDB[(PostgreSQL <br/> alldare_media)]

    %% Event Backbone
    Posts -->|Post_Created| Redis[(Redis <br/> Streams/ZSETs)]

    %% Media Strategy (Golden Rule: No Proxying)
    Media -.->|1. Handshake| S3
    User -.->|2. Direct Upload| S3
    CDN --> S3
    User -->|3. Direct Download| CDN

    %% Styling
    classDef database fill:#f9f,stroke:#333,stroke-width:2px;
    classDef storage fill:#fff,stroke:#333,stroke-width:2px,stroke-dasharray: 5 5;
    class AuthDB,PostsDB,MediaDB database;
    class S3 storage;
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
*   **[alldare-frontend](file:///home/ben/Projects/alldare/alldare-frontend)**: Web application interface.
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

### Local Services Stack
1. Ensure Docker is running.
2. Navigate to the Docker configuration directory inside [alldare-infrastructure](file:///home/ben/Projects/alldare/alldare-infrastructure/docker) and spin up the services:
   ```bash
   cd alldare-infrastructure/docker && docker compose -f docker-compose.local.yml up -d
   ```
3. Run Maven tests from the root parent or individual service folders to verify compilation.
