# Workspace Guidelines for AI Agents (AGENTS.md)

This workspace co-locates the decentralized repositories that collectively form the Harborline Platform. Follow these rules, architectural topologies, and constraints strictly when analyzing or modifying code.

> [!IMPORTANT]
> Do not execute major backend API modifications, schema changes, or UI updates without proposing a step-by-step plan and receiving explicit user alignment first.

---

## 1. Workspace Architecture & Project Topology

### Parent Workspace Structure
- The parent directory (`harborline-parent-stateful`) tracks coordination scripts, orchestration files, and master documentation.
- All functional microservices, libraries, and clients reside in independent, untracked sub-directories (ignored via `./.gitignore`).
- **Bootstrap Command:** Execute `./setup-workspace.sh` to initialize a new local development environment.

### Platform Component Mapping
The platform is decoupled into specialized domain modules. When assigned a task, first locate the relevant directory:

<Image src="image_agent_tag_15770767506764256826" alt="Microservices architecture routing client applications through an API gateway layer to specific independent downstream backend microservices" caption="Harborline Platform Routing Topology" />

#### Client & Edge Layers
- **`./harborline-gateway`**: OpenResty edge ingress proxy microservice routing client traffic, handling CORS, rate limiting, and SSL termination.
- **`./harborline-admin-gateway`**: OpenResty edge ingress proxy microservice dedicated to Droplet B staff operations, unifying single-origin access across `/`, `/api/`, `/logs/`, and `/flags/`.
- **`./harborline-publisher`**: Angular Web UI dedicated podcast & vodcast creator publishing studio SPA.
- **`./harborline-phase0-ui`**: Legacy Phase 0 Angular Web UI application.
- **`./harborline-web`**: Angular Web UI main social platform application serving static SPA assets and user workflows.
- **`./harborline-api`**: Backend-For-Frontend (BFF) and API Gateway. Orchestrates requests from public clients and translates them downstream to platform microservices via gRPC.
- **`./harborline-admin-api`**: Dedicated Stateless Staff Backend-For-Frontend (BFF) orchestrator microservice routing REST queries to downstream microservices via gRPC.
- **`./harborline-admin-ui`**: Angular Web UI staff control-plane SPA served on Droplet B behind `harborline-admin-gateway` (Nginx port `80`).
- **`./harborline-mobile`**: Kotlin Multiplatform (KMP) client application targeting Android and iOS. Built with a "Shared Logic Only" structure (ViewModels/API in `:shared`, native Jetpack Compose for Android UI).
- **`./harborline-sms-mock`**: WireMock 3.x telephony simulator (Twilio/Plivo OTP & async delivery callbacks) for local/test environments.

#### Core Java Microservices (Spring Boot 4.x / JDK 25)
- **`./harborline-auth`**: Authentication, token signing, session lifecycle, and security validation.
- **`./harborline-admin`**: Core stateful administrative operations microservice managing audit trails (`stream:admin:audit`), staff workflows, and moderation records.
- **`./harborline-posts`**: Core ingestion and storage engine for user updates. Always use the domain term `posts` (never refer to updates as "Dares").
- **`./harborline-feeds`**: High-performance fan-out engine handling timeline generation. Uses the `harborline-messaging` broker (Apache Kvrocks in staging/prod, Valkey 8.0 in local dev) via Valkey GLIDE and Valkey 8.0 in-memory timeline caches. *(Note: `harborline-messaging` is the broker container alias, not a separate Java repo.)*
- **`./harborline-comments`**: Dedicated service managing contextual interaction threads on posts.
- **`./harborline-profiles`**: User identity accounts, metadata, custom shop tabs, and social graphs.
- **`./harborline-media`**: Asset upload processing, GPU 4K video transcoding queues, storage provisioning, and CDN delivery orchestration.
- **`./harborline-podcasts`**: Open RSS 2.0 / Atom 1.0 podcast & vodcast syndication, Apple Podcasts iTunes XML extensions, and Strategy B live chunked MP3 streaming proxy.
- **`./harborline-notifications`**: Stateless event-routing engine dispatching live SSE streams and push alerts, running on HTTP port 8088.
- **`./harborline-statistics`**: Async analytics processing, ClickHouse watch-time telemetry, 3-second view verification, and anti-fraud bot detection.
- **`./harborline-financial`**: User subscription billing engine (Stripe Checkout sessions, Stripe Customer Portal, webhook ingestion, tier synchronization) running on HTTP port 8087 / gRPC port 9087 in sandbox/test mode. *(Future Phase 2: Stripe Connect Express creator payouts & ledger accounting).*
- **`./harborline-ads`**: Privacy-preserving contextual ad gateway and auction engine (`harborline-parent`, HTTP port 8085 / gRPC port 9085, backed by Valkey/Redis). Operates as a zero-fill / AdButler DAI gRPC gateway in early phases ahead of native second-price auctions.

#### Future Development Microservices (Planned)
- **`./harborline-commerce`**: *(Future Development)* Dedicated e-commerce microservice executing Dual Operating Model: Model A (Shopify/WooCommerce API sync & order routing) and Model B (Headless MedusaJS / Shopizer storefronts for digital downloads & print-on-demand merch).
- **`./harborline-support`**: *(Future Development)* Customer support operations, ticket triage, and self-hosted Chatwoot FLOSS priority SLA queue management (<24h Free, <4h `Harborline+`, <1h `Creator Pro`).

#### Documentation & Strategy Manifests
- **Business & Strategy (`./docs/business/`)**:
  - **`./docs/business/business_plan.md`**: Master Strategic Executive Business Plan (financial projections, unit economics, 315-user break-even, citations, 18-month use of funds).
  - **`./docs/business/monetization_design.md`**: Master Creator Revenue Sharing Framework, `Harborline+` ($4.99/mo) and `Creator Pro` ($14.99/mo) SaaS tiers, E2EE vault boundaries, and Stripe Connect payout schedules.
  - **`./docs/business/investor_pitch_evaluation.md`**: Investor Pitch Evaluation & Pitch Readiness Checklist.
  - **`./docs/business/phased_rollout_plan.md`**: Master Operational Phased Rollout Plan (4-phase roadmap across microservices, infrastructure costs, monetization milestones, and hyper-scale native ad engine).
  - **`./docs/business/phase0_competitor_landscape.md`**: Phase 0 Competitor Landscape & Strategy (Harborline Publisher vs. Spotify for Podcasters, Buzzsprout, Transistor, Repurpose.io; toolchain convergence; defensible moats).
- **Domain Feature Architectures (`./docs/features/`)**:
  - **`./docs/features/podcast_design.md`**: Dedicated Podcast & Vodcast Syndication Architecture (`harborline-podcasts`), open RSS 2.0 / Atom 1.0 feed generation, and Strategy B live chunked MP3 streaming proxy.
  - **`./docs/features/phase0_design_document.md`**: Phase 0 Harborline Publisher Technical Design Document (local domains, Docker Compose stack, component specs).
  - **`./docs/features/commerce_design.md`**: Dedicated E-Commerce Architecture (`harborline-commerce`), MedusaJS vs Shopizer headless engines, and `stream:commerce:orders` Redis Stream integration.
  - **`./docs/features/ads_design.md`**: Privacy-Aligned Ad Network Architecture (`harborline-ads`), AdButler / EthicalAds SaaS strategy, and Valkey in-memory auction engine mechanics.
  - **`./docs/features/e2ee_messaging_design.md`**: Signal Protocol End-to-End Encryption zero-knowledge relay architecture.
  - **`./docs/features/group_management_design.md`**: Group identity, role hierarchy, and media permission architecture.
  - **`./docs/features/mobile_number_registration_design.md`**: SMS OTP registration, phone verification, and toll-fraud defense.
- **Infrastructure & Topology (`./docs/infrastructure/`)**:
  - **`./docs/infrastructure/master_infrastructure_plan.md`**: Master Infrastructure Plan (Dual-Droplet Private VPC topology, Zero-Trust ingress, Cloud Firewall matrix, Managed Postgres/Spaces, $80/mo break-even budget, and phased scaling roadmap).
  - **`./docs/infrastructure/admin_droplet_infrastructure_design.md`**: Dedicated Isolated Admin Droplet Architecture (air-gapped back-office node, Tailscale WireGuard mesh, zero open public ports, and VPC back-office orchestration).
  - **`./docs/infrastructure/deployment_design.md`**: Production deployment strategy (Option C: DigitalOcean Droplet + Docker Compose + Managed Postgres 16 + DO Spaces CDN).
  - **`./docs/infrastructure/production_cloud_provisioning_and_deployment_plan.md`**: Master Production Cloud Provisioning & Deployment Plan (Option C architecture, sizing specifications, $79.48/mo budget breakdown, and 7-phase deployment topology).
- **Core Architecture & Performance (`./docs/architecture/`)**:
  - **`./docs/architecture/feature_flag_experimentation_design.md`**: Unleash Feature Flag & Experimentation Engine Architecture (Unleash control plane on Droplet B, client evaluation via `harborline-api` BFF, SubscriptionTierStrategy, and ClickHouse telemetry).
  - **`./docs/architecture/valkey_chronicle_glide_messaging_architecture.md`**: Next-Generation Messaging System Architecture & Migration Plan (Tiered Hybrid Messaging: Chronicle Queue L1 WAL, Valkey 8.x Streams, and Valkey GLIDE Rust FFI driver).
  - **`./docs/architecture/request_id_distributed_tracing_plan.md`**: End-to-End Request IDs (`X-Request-ID`) & Distributed Tracing Implementation Plan.
  - **`./docs/architecture/graalvm_native_migration_plan.md`**: GraalVM 25 Native Image Migration Plan (phased AOT migration for stateless and stateful Java 25 / Spring Boot 4.x microservices with JIT fallback).
- **Future Plans (`./docs/future_plans/`)**:
  - **`./docs/future_plans/apple_sso_registration_and_authentication_plan.md`**: Sign in with Apple (Apple SSO) Registration & Authentication Plan (web OIDC and native iOS `ASAuthorizationAppleIDCredential` exchange; tabled for future phase).
  - **`./docs/future_plans/droplet_a_telemetry_and_fleet_monitoring_implementation_plan.md`**: Droplet A Telemetry, Fleet Health Probing & Analytics Aggregation Implementation Plan.
- **Operations, Security & Audits (`./docs/operations/`)**:
  - **`./docs/operations/staging_verification_and_k6_report.md`**: Ephemeral Dual-Droplet Staging Verification & Intra-VPC `k6` Load Benchmark Report (Nov 27, 2026 historical run: 20+9 container deployment, 31/31 tests across 8 suites at that time, `rss-syndication` / `rate-limit-burst` / `stepped-streaming` 500-VU benchmarks; suite now covers 12 suites / 51 tests).
  - **`./docs/operations/phase0_staging_deployment_and_test_report.md`**: Master Phase 0 Staging Deployment & Functional Verification Report (13-container deployment, 100% pass rate across 27 remote functional tests, root-cause defect remediations, and cloud production recommendations).
  - **`./docs/operations/staging_deployment_checklist.md`**: Staging Deployment Checklist (Dual-Droplet Ephemeral Cloud, credentials pre-flight, snapshot selection, automated 12-suite / 51-test functional verification, and cost-halting teardown).
  - **`./docs/operations/production_cloud_provisioning_runbook.md`**: Master Production Cloud Provisioning & Deployment Runbook (Phase 0 step-by-step CLI execution: DigitalOcean Droplet A, Managed Postgres 16, Spaces CDN, Cloudflare Full Strict SSL, UFW hardening, and compose stack bringup).
  - **`./docs/operations/ephemeral_staging_runbook.md`**: Ephemeral Staging Environment Runbook (Snapshot & Destroy lifecycle, ~98% staging cost reduction, < 2 min spin-up, and automated testing verification).
  - **`./docs/operations/operational_verification_runbook.md`**: Operational Verification & Local Execution Runbook (local stack bootstrap, container mesh health, automated smoke test suite, and production deployment execution checklist).
  - **`./docs/operations/pre_launch_checklist.md`**: Master Pre-Public Launch Security & Operational Checklist.
  - **`./docs/operations/platform_review_2026_10_01.md`**: Comprehensive Security & Architecture Audit Report.
  - **`./docs/operations/incident_alerting_and_notification_plan.md`**: Master Incident Alerting & Notification Strategy Plan (Slack Webhooks & Twilio SMS fan-out).
  - **`./docs/operations/rollback_and_disaster_recovery_runbook.md`**: Master Rollback & Disaster Recovery Runbook (5-Tier recovery matrix, Unleash kill-switches, container rollbacks, database PITR, postmortem protocol).

#### Shared Foundations & Infrastructure
- **`./harborline-parent`**: Base parent POM containing shared Java 25 / Spring Boot 4.x configurations, build plugins, linting standards, and non-DB dependency management. Enforces the platform $\ge 80\%$ JaCoCo test coverage verification check.
- **`./harborline-parent-stateful`**: Stateful parent POM inheriting from `harborline-parent`, adding PostgreSQL, JPA, JDBC, and Testcontainers database dependencies.
- **`./harborline-common`**: Shared backend Java schemas, DTOs, protobuf definitions, cross-service event contracts, and Redis stream definitions (stateless).
- **`./harborline-common-stateful`**: Shared stateful library providing `BaseEntity`, the high-throughput Tiered Hybrid Transactional Outbox (`ChronicleOutboxPublisher`, `TransactionalOutboxCoordinator`, and `ChronicleOutboxFlusher`), and Valkey GLIDE configurations for all PostgreSQL-backed microservices.
- **`./harborline-design-system`**: Unified UX tokens, shared UI layout components, and iconography definitions matching across web and mobile spaces.
- **`./harborline-infrastructure`**: Docker Compose, Kubernetes manifests, configuration profiles, and environment orchestrations.

---

## 2. Core Technical Constraints

### Java Backend Standards
- **Frameworks:** Spring Boot 4.x using Spring 7.x patterns. For unit and integration mocking, always use `@MockitoBean` for mock injection.
- **Database & Flyway Migration Standards (Archive-Before-Drop):** PostgreSQL. Transactional domain entities **must** utilize `java.util.UUID` for primary/foreign keys and `java.time.Instant` (mapped to `TIMESTAMP WITH TIME ZONE`) for timestamps. Inherit common entity fields from `social.harborline.common.stateful.domain.BaseEntity`. *Exceptions:* Static lookup dictionaries (such as `Role`, keyed by `Integer`, and `IdentityProvider`, keyed by `String` `code`), idempotency deduplication ledgers (such as `ProcessedWebhook`, keyed by Stripe `String` `eventId`), and singleton synchronization cursors (such as `PodcastSyndicationWatermark`, keyed by `DirectoryName` enum for single-row directory uniqueness) are permitted non-UUID primary keys where structurally justified. **Destructive Migration Prohibition:** Flyway migrations **must never** execute raw `DROP TABLE` or `DROP COLUMN` on existing data. Retiring columns or tables must adhere strictly to the **Archive-Before-Drop** pattern (renaming to `_archive_<date>_<col>` or `_archive_<table_name>_<date>`) preserving data on disk for at least 90 days before permanent purging. All schema changes must follow the Expand/Contract pattern to ensure backwards-compatible, zero-downtime container rollbacks. Pre-migration snapshots (`backup-db.sh cluster`) must precede container updates, and single-table recovery must use `restore-table.sh`.
- **Asynchronous Messaging:** Inter-service distribution uses Redis Streams. Structure schemas precisely to match `./harborline-common`. Hardcoded literal stream key strings (e.g. `"stream:posts"`) are forbidden in backend logic; always import and use the centralized constants defined in `social.harborline.common.messaging.StreamKeys` (e.g. `StreamKeys.POSTS`, `StreamKeys.COMMERCE_ORDERS`, `StreamKeys.MESSAGING_EVENTS`).
- **Transactional Outbox Processing:** Inter-service event publication utilizes the Tiered Hybrid Messaging outbox provided by `./harborline-common-stateful` (`TransactionalOutboxCoordinator` & `ChronicleOutboxPublisher`). Domain events are written to a low-latency Chronicle Queue L1 write-ahead log (WAL) on disk and flushed asynchronously to Valkey Streams via `ChronicleOutboxFlusher` and `GlideClient` (bypassing relational DB polling tables).
- **Testing & Coverage Build Guardrail:** Integration tests hitting a datastore **must** use Testcontainers. Web layers use `@WebMvcTest` with `@MockitoBean`. A minimum test coverage threshold of **80%** is enforced and maintained across all backend services (via JaCoCo in `harborline-parent` during `mvn verify`). All active backend microservices meet or exceed this platform standard (e.g. `harborline-podcasts` at 87% and `harborline-statistics` at 95%). Pure schema/DTO contract libraries (`harborline-common`) are exempted (`jacoco.skip=true`). Fast packaging without test execution is preserved via `-DskipTests`.

### API Client Verification
- The mobile app client is auto-generated from `./harborline-mobile/api-contract.yaml` via OpenAPI generator. Do not manually modify generated client code.

### Web UI / Client Standards (Angular)
- **Service Initialization:** To prevent circular dependency errors in Angular HTTP interceptors during application bootstrap, do not run HTTP/API requests directly inside service constructors. Always execute service initialization/boot tasks inside deferred microtasks (e.g., `queueMicrotask(() => this.init())` or `setTimeout(() => this.init(), 0)`).
- **Responsive Layout Design:** All user interfaces (`harborline-publisher`, `harborline-web`, `harborline-phase0-ui`, and web clients) **must** be fully responsive across mobile, tablet, and desktop viewports using fluid containers, responsive flex/grid layouts, and breakpoint utility classes.

### Code Quality & Architectural Principles

#### 1. No Magic Values
- **Never use magic strings or magic numbers.**
- **In Java (Spring Boot):** Represent types, roles, and states using rich Enums. Use `@Value` or `@ConfigurationProperties` for external configurations rather than hardcoded environment strings.
- **In TypeScript (Angular):** Use strict `readonly` Enums or string literal union types. Store application constants in environment configurations.

#### 2. Clean Imports & Scope
- **In Java:** Use only single-class imports. Never use wildcard imports (e.g., avoid `import java.util.*;`). Do not use Fully Qualified Names (FQN) in the code unless explicitly required to resolve a direct naming collision.
- **In TypeScript:** Use named imports. Avoid importing entire modules as namespaces (e.g., avoid `import * as X`) unless necessary. Use explicit `import type` for type-only imports to optimize tree-shaking.

#### 3. Shared Dependencies & Multi-Repo Strategy (DRY Principle)
- **Do not duplicate code, logic, or constants across components.**
- Any configuration values, shared constants, or shared DTO types referenced across more than one repository must be extracted into a common shared dependency (e.g., a shared Maven artifact for Java such as `harborline-common` / `harborline-common-stateful` or a shared npm package for TypeScript).
- Because these are entirely separate repositories, do **NOT** duplicate code or constants locally to bypass this rule.
- Design code under the assumption that changes to shared values require updating and publishing the central package/artifact using proper version control.

#### 4. Control Flow (Fail-Fast Coding Style)
- Strictly follow the fail-fast coding style. Use guard clauses at the top of methods/functions to validate inputs and throw exceptions or return early.
- Minimize code nesting, complex loops, and deep conditional `if/else` blocks.

#### 5. Object-Oriented Design & Architecture (SOLID Principles in Spring & Angular)
- **Single Responsibility (SRP):** Restrict Spring Stereotypes (`@RestController`, `@Service`, `@Repository`) and Angular Components/Services to a single domain responsibility. Do not leak database or HTTP logic into core business services.
- **Open/Closed (OCP):** Design modules to be open for extension but closed for modification. Prefer polymorphism and behavioral abstraction over massive, rigid `switch/case` or `if/else` blocks.
- **Liskov Substitution (LSP):** Subclasses or implemented interfaces must fully honor the contract of their parent type.
- **Interface Segregation (ISP):** Keep interfaces small, lean, and client-specific. Do not force classes to implement methods they do not use.
- **Dependency Inversion (DIP / Framework DI):** Leverage framework native Dependency Injection. Always depend on abstractions (interfaces) rather than concrete implementations where possible.
  - **In Spring Boot:** Use constructor injection (via `@RequiredArgsConstructor` or explicit constructors). Never use field injection (`@Autowired` on fields).
  - **In Angular:** Use constructor injection or the native `inject()` function for Services. Never manually instantiate services using the `new` keyword.

---

## 3. Running & Debugging the Emulator (Native Host)
Execute these helper scripts from the root directory when testing mobile workflows:
- **Launch Emulator:** `./start-emulator.sh [optional_avd_name]` or `./harborline mobile emulator [avd_name]` (Locates and boots the native Android Virtual Device).
- **Build & Deploy:** `./deploy-to-emulator.sh` or `./harborline mobile deploy` (Compiles the KMP project, builds the APK, and deploys it directly to the active emulator target).
- **View Logcat:** `./harborline mobile logs` (Tails filtered logcat for `social.harborline.mobile`).

---

## 4. Operational Boundaries & Guardrails
- **Domain Terminology (Media Library & Posts):** Always use the domain term `Media Library` for user/creator uploaded media storage and browsing (never refer to user media storage as "Media Vault" or "Vault"). Always use the domain term `posts` (never refer to updates as "Dares"). Cryptographic/compliance features (such as Signal zero-knowledge chat backups or Stripe PCI token vaulting) remain technical encryption descriptions.
- **Automated Git Operations & PR Submission Workflow:** Autonomous git staging, commits, and pushes are permitted on topic/feature branches. Agents must push feature branches to GitHub and use GitHub CLI (`gh pr create`) to submit Pull Requests. Agents **must NOT** rebase or merge pull requests to `master` (no `gh pr merge`, `git merge`, or `git rebase` into `master`); PR merge decisions and trunk integrations are reserved for maintainers and CI pipelines.
- **Trunk-Based Development (TBD):** All platform repositories are developed using Trunk-Based Development. The `master` branch is the authoritative, continually releasable trunk. Long-lived feature branches (`develop`, `staging`, `release/*`) are strictly prohibited. In-progress or incomplete features must merge directly to trunk dark/inactive behind feature flags (via `social.harborline.common.featureflag.FeatureFlagEvaluator` or client `@if (flags.isEnabled(...))`). Feature branches, when used, must be short-lived (< 24–48 hours) and integrated frequently. If the trunk breaks, repairing the trunk takes absolute priority over new feature development.
- **No Direct Commits or Merges to Master by Agents (Enforced via Pre-Push Hook & GitHub):** Direct commits and direct pushes to `master` are strictly prohibited across all platform repositories. Changes must arrive on `master` exclusively via pull requests merged or rebased (linear history) after clearing all automated CI status checks. This is enforced locally across all workspace repositories via the Git pre-push hook (`.githooks/pre-push`, installed via `./scripts/install-git-hooks.sh` or `./setup-workspace.sh`) and on the remote via GitHub Branch Protection / Rulesets. Agents must only create and submit PRs, never merge them.
- **Secret & Key Isolation:** Plaintext credentials, live OAuth secrets, and production RSA private keys must **NEVER** be committed to version control. Production JWT signing keys are externalized to secret managers and mounted into `JWT_PRIVATE_KEY_PATH` / `JWT_PUBLIC_KEY_PATH`, or dynamically verified by edge proxies and services via the `/oauth2/jwks` discovery endpoint. Keys in `harborline-infrastructure/keys/` are strictly mock local development keys and must never be deployed to production.
- **Error Resiliency:** Stream event listeners **must** catch serialization and processing exceptions gracefully. Never let an unhandled error bubble out and block the Redis messaging streams.
- **Data Anonymization:** Raw database UUID strings must **never** be exposed directly to end-users in user-facing views. Always resolve them to handles, usernames, or user-friendly labels.
- **PCI Payment Compliance:** Never log or store raw credit card PII. Payment processing is handled exclusively by **Stripe & Stripe Connect Express** using tokenized Customer (`cus_xxx`) and PaymentMethod (`pm_xxx`) identifiers.
- **JSON Robustness:** Always set up JSON deserializers to ignore unexpected payload keys (`ignoreUnknownKeys = true` in Kotlin and Jackson) to prevent application crashes during zero-downtime rolling microservice updates.
- **Iconography Consistency:** Design symbols for user reactions (likes, comments, reposts, shares) and core navigation paradigms must use identical visual design system mappings across both the mobile client (`./harborline-mobile`) and the web client (`./harborline-web`).
- **No Magic Values & Prohibition of Hardcoded Literals:** Never use magic strings or magic numbers across UI components, ViewModels, backend services, or repositories. In Java (Spring Boot), represent types, roles, and states using rich Enums, and use `@Value` or `@ConfigurationProperties` for external configurations rather than hardcoded environment strings. In TypeScript (Angular), use strict `readonly` Enums or string literal union types, and store application constants in environment configurations. User-facing strings must be localized via `strings.xml` / `Localizable.strings`, and route keys/stream keys must use centralized constants (e.g. `StreamKeys`, `SecurityConstants`, or `ApiRoutes`).
- **Mandatory UI Responsiveness:** User interfaces across web and mobile applications must be fully responsive and render cleanly without layout overflow, broken button widths, or horizontal clipping on any screen resolution from mobile devices (360px+) to ultra-wide desktop viewports.
- **Mermaid ER Diagram Standards (Mermaid v9.1.7 Compatibility):** When authoring Mermaid `erDiagram` blocks in Markdown documentation:
  1. Modifiers on attribute lines MUST be strictly a single `PK` or `FK` (never combine like `PK, FK`, `PK FK`, or use `UK`). Place additional key references inside double quotes, e.g. `uuid comment_id PK "FK to comments.id"`.
  2. Types must be simple alphanumeric identifiers (e.g. `uuid`, `varchar`, `bigint`, `timestamp`, `boolean`, `jsonb`, `int`, `text`). Avoid special characters or spaces in type names.
  3. Never insert empty blank lines directly between ` ```mermaid ` and `erDiagram`.