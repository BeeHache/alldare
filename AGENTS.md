# Workspace Guidelines for AI Agents (AGENTS.md)

This workspace co-locates the decentralized repositories that collectively form the Alldare Platform. Follow these rules, architectural topologies, and constraints strictly when analyzing or modifying code.

> [!IMPORTANT]
> Do not execute major backend API modifications, schema changes, or UI updates without proposing a step-by-step plan and receiving explicit user alignment first.

---

## 1. Workspace Architecture & Project Topology

### Parent Workspace Structure
- The parent directory (`alldare-parent`) tracks coordination scripts, orchestration files, and master documentation.
- All functional microservices, libraries, and clients reside in independent, untracked sub-directories (ignored via `./.gitignore`).
- **Bootstrap Command:** Execute `./setup-workspace.sh` to initialize a new local development environment.

### Platform Component Mapping
The platform is decoupled into specialized domain modules. When assigned a task, first locate the relevant directory:

<Image src="image_agent_tag_15770767506764256826" alt="Microservices architecture routing client applications through an API gateway layer to specific independent downstream backend microservices" caption="Alldare Platform Routing Topology" />

#### Client & Edge Layers
- **`./alldare-frontend`**: Contains the API Gateway (ingress proxy routing client traffic) and the Angular Web UI application.
- **`./alldare-mobile`**: Kotlin Multiplatform (KMP) client application targeting Android and iOS. Built with a "Shared Logic Only" structure (ViewModels/API in `:shared`, native Jetpack Compose for Android UI).

#### Core Java Microservices (Spring Boot 4.x / JDK 25)
- **`./alldare-auth`**: Authentication, token signing, session lifecycle, and security validation.
- **`./alldare-posts`**: Core ingestion and storage engine for user updates. Always use the domain term `posts` (never refer to updates as "Dares").
- **`./alldare-feeds`**: High-performance fan-out engine handling timeline generation. Uses DragonflyDB / Redis Streams for fast event distribution.
- **`./alldare-comments`**: Dedicated service managing contextual interaction threads on posts.
- **`./alldare-profiles`**: User identity accounts, metadata, and social graphs.
- **`./alldare-media`**: Asset upload processing, storage provisioning, and CDN delivery orchestration.
- **`./alldare-statistics`**: Async analytics processing, view counts, and engagement metrics tracking.

#### Shared Foundations & Infrastructure
- **`./alldare-parent-stateless`**: Base parent POM containing shared Java 25 / Spring Boot 4.x configurations, build plugins, linting standards, and non-DB dependency management.
- **`./alldare-parent`**: Stateful parent POM inheriting from `alldare-parent-stateless`, adding PostgreSQL, JPA, JDBC, and Testcontainers database dependencies.
- **`./alldare-common`**: Shared backend Java schemas, DTOs, cross-service event contracts, and Redis stream definitions (stateless).
- **`./alldare-design-system`**: Unified UX tokens, shared UI layout components, and iconography definitions matching across the web and mobile spaces.
- **`./alldare-infrastructure`**: Docker Compose, Kubernetes manifests, configuration profiles, and environment orchestrations.

---

## 2. Core Technical Constraints

### Java Backend Standards
- **Frameworks:** Spring Boot 4.x using Spring 7.x patterns. For unit and integration mocking, always use `@MockitoBean` for mock injection.
- **Database:** PostgreSQL. Entities **must** utilize `java.util.UUID` for primary/foreign keys and `java.time.Instant` (mapped to `TIMESTAMP WITH TIME ZONE`) for timestamps.
- **Asynchronous Messaging:** Inter-service distribution uses Redis Streams. Structure schemas precisely to match `./alldare-common`. Hardcoded literal stream key strings (e.g. `"stream:posts"`) are forbidden in backend logic; always import and use the centralized constants defined in `online.alldare.common.messaging.StreamKeys`.
- **Testing:** Integration tests hitting a datastore **must** use Testcontainers. Web layers use `@WebMvcTest` with `@MockitoBean`.

### API Client Verification
- The mobile app client is auto-generated from `./alldare-mobile/api-contract.yaml` via OpenAPI generator. Do not manually modify generated client code.

### Web UI / Client Standards (Angular)
- **Service Initialization:** To prevent circular dependency errors in Angular HTTP interceptors during application bootstrap, do not run HTTP/API requests directly inside service constructors. Always execute service initialization/boot tasks inside deferred microtasks (e.g., `queueMicrotask(() => this.init())` or `setTimeout(() => this.init(), 0)`).

---

## 3. Running & Debugging the Emulator (Native Host)
Execute these helper scripts from the root directory when testing mobile workflows:
- **Launch Emulator:** `./start-emulator.sh [optional_avd_name]` (Locates and boots the native Android Virtual Device).
- **Build & Deploy:** `./deploy-to-emulator.sh` (Compiles the KMP project, builds the APK, and deploys it directly to the active emulator target).

---

## 4. Operational Boundaries & Guardrails
- **Git Commits:** **DO NOT automatically commit code.** Modifications must stop at the local file system layer. Creating commits, pulling branches, or executing git pushes must not be part of your autonomous execution steps.
- **Error Resiliency:** Stream event listeners **must** catch serialization and processing exceptions gracefully. Never let an unhandled error bubble out and block the Redis messaging streams.
- **Data Anonymization:** Raw database UUID strings must **never** be exposed directly to end-users in user-facing views. Always resolve them to handles, usernames, or user-friendly labels.
- **JSON Robustness:** Always set up JSON deserializers to ignore unexpected payload keys (`ignoreUnknownKeys = true` in Kotlin and Jackson) to prevent application crashes during zero-downtime rolling microservice updates.
- **Iconography Consistency:** Design symbols for user reactions (likes, comments, reposts, shares) and core navigation paradigms must use identical visual design system mappings across both the mobile client (`./alldare-mobile`) and the web client (`./alldare-frontend`).