# Master Deployment & CI/CD Strategy — Design Document

> [!NOTE]
> This is the **unified master deployment and CI/CD architectural design document** for the Alldare Platform. It captures the backend cloud infrastructure strategy on DigitalOcean, containerized backing stores (PostgreSQL, Apache Kvrocks, Valkey 8.0, ClickHouse, Spaces CDN), environment security, and the GitHub Actions automated build, signing, and release pipelines for both Android and iOS mobile applications.

---

## 1. Executive Summary & End-to-End System Topology

The Alldare platform is decoupled into specialized microservices, web gateway, and multiplatform mobile clients:

```mermaid
flowchart TB
    subgraph "Clients Layer"
        MOB_IOS["iOS Native App (SwiftUI)<br/>TestFlight / App Store"]
        MOB_AND["Android Native App (Compose)<br/>Play Store / Firebase"]
        WEB_UI["Angular Web UI<br/>(Nginx / CDN)"]
    end

    subgraph "Edge & Ingress (DigitalOcean)"
        DO_LB["DigitalOcean Load Balancer<br/>(TLS / HTTPS)"]
        WEB_UI & MOB_IOS & MOB_AND --> DO_LB
        DO_LB --> ING["OpenResty / Nginx Ingress Gateway"]
    end

    subgraph "Backend Microservices Mesh (DigitalOcean Droplet / DOKS)"
        ING --> AUTH["alldare-auth (9000)"]
        ING --> POSTS["alldare-posts (8080)"]
        ING --> FEEDS["alldare-feeds (8082)"]
        ING --> PROF["alldare-profiles (8083)"]
        ING --> COMM["alldare-comments (8086)"]
        ING --> MEDIA["alldare-media (8081)"]
        ING --> NOTIF["alldare-notifications (8088)"]
        ING --> STATS["alldare-statistics (8084)"]
    end

    subgraph "Data & Analytics Backing Stores"
        AUTH & POSTS & PROF & FEEDS & COMM --> DO_PG["DO Managed PostgreSQL 16"]
        FEEDS & NOTIF & STATS --> MSG["Apache Kvrocks<br/>Persistent Streams"]
        FEEDS & AUTH & PROF --> VK["Valkey 8.0<br/>In-Memory Cache"]
        STATS --> CH["ClickHouse (v24+)<br/>Columnar Analytics"]
        MEDIA --> DO_SPACES["DigitalOcean Spaces (S3) + CDN"]
    end
```

---

## 2. Backend Cloud Deployment Architecture (DigitalOcean)

### 2.1 Deployment Option Matrix

> [!IMPORTANT]
> **Selected Architectural Strategy:** Launch on **Option C** (Single 8 GB Droplet + Docker Compose + DO Managed Postgres 16 + DO Spaces CDN at ~$68/mo) for maximum speed to market and 1:1 parity with local development. When platform traffic or container replica demands require horizontal scaling, execute zero-downtime migration to **Option B** (DigitalOcean Kubernetes DOKS).

| Architecture Strategy | System Components | Est. Monthly Cost | Evaluation & Suitability |
| :--- | :--- | :--- | :--- |
| **Option C: Docker Compose Droplet (Active Initial Launch)** | **1× High-Perf Droplet (4 vCPU / 8 GB RAM)** running Docker Compose stack (Apache Kvrocks, Valkey 8.0, ClickHouse, microservices) + **DO Managed Postgres 16** + **DO Spaces S3/CDN**. | **~$68 / month** | **Selected for Initial Launch.** 1:1 parity with local Docker Compose setup. Lowest cost and zero operational friction. |
| **Option D: Docker Swarm Cluster (Planned Phase 2 Scaling)** | **2–3 Droplets in Private VPC (1 Manager + 1–2 Workers)** running `docker stack deploy` + **DO Managed Postgres 16** + **DO Spaces S3/CDN**. | **~$105 – $140 / month** | **Planned for Phase 2.** True zero-downtime rolling updates (`order: start-first`), automated container self-healing, and Raft-encrypted secrets with 100% Compose file reuse and zero Kubernetes overhead. |
| **Option B: DigitalOcean Kubernetes (Target Hyper-Scale)** | **2–3 Worker Node DOKS Cluster** (`s-2vcpu-4gb`). StatefulSets for Apache Kvrocks, Valkey & ClickHouse + Nginx Ingress + DO Managed Postgres. | **~$68 – $92 / month** | **Target for Scale Phase.** Java microservices pool RAM dynamically across cluster nodes. Native gRPC pod-to-pod DNS and auto-scaling. |
| **Option A: App Platform (PaaS) + Droplet** | 10 App Platform PaaS service containers + separate Droplet for non-HTTP stateful stores (Kvrocks, Valkey & ClickHouse). | **~$94 – $164 / month** | Not selected. Higher cost; rigid 512MB per-container limit creates JVM OOM risk. Hybrid management complexity. |

### 2.1.1 Evolutionary Scaling Path: Compose $\rightarrow$ Docker Swarm $\rightarrow$ Kubernetes
To prevent premature orchestration complexity while ensuring a seamless, uninterrupted growth trajectory:
1. **Phase 1 (Active Launch): Single-Node Docker Compose (Option C):** Delivers the fastest path to production, lowest operating cost ($68–$80/mo), and 1:1 parity with local development environments.
2. **Phase 2 (Growth & High Availability): Multi-Node Docker Swarm (Option D):** Unlocks zero-downtime rolling deployments (`order: start-first`), node failover, and routing mesh load balancing across 2–3 Droplets in `alldare-vpc-nyc3` without rewriting Dockerfiles or paying the 2GB/node Kubernetes memory tax.
3. **Phase 3+ (Hyper-Scale): DigitalOcean Kubernetes (Option B):** Adopted when traffic and organizational scale warrant dynamic Horizontal Pod Autoscaling (HPA) and multi-region clusters.

> [!TIP]
> **Ephemeral Staging Environment (Snapshot & Destroy):** Staging runs on an on-demand Droplet provisioned from an immutable golden snapshot (`alldare-staging-golden-vX`) and destroyed immediately after pre-release verification. This preserves 1:1 production parity while dropping staging compute costs from $48.00/mo to **~$0.60–$1.20/mo** in snapshot storage. See [Phase 7 of the Cloud Provisioning Runbook](file:///home/ben/Projects/alldare/docs/infrastructure/production_cloud_provisioning_and_deployment_plan.md#phase-7-ephemeral-staging-environment-operations-snapshot--destroy-runbook).

---

### 2.2 Backing Store Architecture

#### 1. PostgreSQL 16 (Transactional Relational Data)
- **Target Services:** `alldare-auth`, `alldare-posts`, `alldare-profiles`, `alldare-feeds`, `alldare-comments`.
- **Hosting:** DigitalOcean Managed Database for PostgreSQL 16 (`alldare-db`).
- **Initialization:** Automated schema provisioning script (`docker/configs/postgres-init.sql`) runs at database cluster creation to set up isolated tenant databases (`alldare_auth`, `alldare_posts`, etc.).
- **Security:** Requires TLS (`?sslmode=require` appended to Java JDBC connection strings).

#### 2. Apache Kvrocks & Valkey 8.0 (Event Stream Broker & Cache)
- **Target Services:** High-velocity persistent stream messaging via Apache Kvrocks (`messaging:6379`), and user session/feed caching via Valkey 8.0 (`cache:6380`).
- **Hosting:** Containerized Apache Kvrocks (`apache/kvrocks:latest`) with RocksDB disk persistence, and containerized Valkey (`valkey/valkey:8.0-alpine`).
- **Policy:** Memory caching enforced via `allkeys-lru` in Valkey; persistent RocksDB storage in Kvrocks prevents event loss without RAM blowup.

#### 3. ClickHouse v24+ (Analytical Ingestion Engine)
- **Target Services:** `alldare-statistics`.
- **Hosting:** Containerized ClickHouse Server (`clickhouse/clickhouse-server:latest-alpine`) attached to DO Block Storage volume (`/var/lib/clickhouse`).
- **Network Configuration:** Configured with `CLICKHOUSE_LISTEN_HOST: "0.0.0.0"` and healthcheck `http://127.0.0.1:8123/ping` to prevent IPv6 binding issues on host Linux kernels.

#### 4. DigitalOcean Spaces (S3) & CDN Asset Delivery
- **Target Service:** `alldare-media`.
- **Storage Policy:**
  - `public/{authorId}/{uuid}{ext}` → Accessible publicly via DigitalOcean CDN URL (`https://alldare-media.nyc3.cdn.digitaloceanspaces.com/...`).
  - `private/{authorId}/{uuid}{ext}` → CDN public access blocked; accessible strictly via S3 Pre-signed URLs generated dynamically by `StorageService`.

---

### 2.3 Environment Security & Secrets Matrix

Secrets are injected dynamically into container runtime environments via GitHub Actions / `.env.production`:

```env
# Database Credentials
POSTGRES_HOST=alldare-db-do-user-12345.b.db.ondigitalocean.com
POSTGRES_PORT=25060
POSTGRES_USER=alldare_admin
POSTGRES_PASSWORD=SECURE_POSTGRES_PASSWORD
POSTGRES_SSL_MODE=require

# Messaging & Cache (Kvrocks / Valkey)
VALKEY_MESSAGING_HOST=alldare-messaging
VALKEY_MESSAGING_PORT=6379
VALKEY_CACHE_HOST=alldare-cache
VALKEY_CACHE_PORT=6379

# ClickHouse
CLICKHOUSE_HOST=alldare-clickhouse
CLICKHOUSE_PORT=8123
CLICKHOUSE_USER=alldare_admin
CLICKHOUSE_PASSWORD=SECURE_CLICKHOUSE_PASSWORD

# Object Storage & CDN
DO_SPACES_ACCESS_KEY=DO00EXAMPLEKEY
DO_SPACES_SECRET_KEY=SECURE_DO_SPACES_SECRET
DO_SPACES_BUCKET=alldare-media
DO_SPACES_REGION=nyc3

# Auth RSA Keys
JWT_PRIVATE_KEY_PATH=/app/keys/private.pem
JWT_PUBLIC_KEY_PATH=/app/keys/public.pem
```

---

## 3. Mobile CI/CD & Release Strategy (`alldare-mobile`)

### 3.1 Dual Platform Runner Strategy

The `alldare-mobile` workspace is a Kotlin Multiplatform (KMP) project consisting of a shared logic core (`:shared`) and two native UI clients (`:androidApp` and `iosApp`).

| Target Platform | GitHub Runner OS | Required Environment | Build Output | Primary Distribution Target |
| :--- | :--- | :--- | :--- | :--- |
| **Android (`:androidApp`)** | `ubuntu-latest` | JDK 21, Android SDK 36 | Signed `.aab` / `.apk` | Google Play Console (Internal / Production) & Firebase App Distribution |
| **iOS (`iosApp`)** | `macos-14` / `macos-15` | **JDK 21** + Xcode 15+ | Signed `.ipa` Package | Apple TestFlight & App Store Connect |

> [!IMPORTANT]
> **Why Java 21 is required on the iOS macOS runner:** Building the native iOS app requires Xcode to execute `./gradlew :shared:embedAndSignAppleFrameworkForXcode` during the build phase to compile the shared Kotlin logic into `shared.xcframework`. Therefore, `actions/setup-java@v4` (Java 21) **must** run before `xcodebuild`.

---

### 3.2 Mobile Secrets & Signing Matrix

All cryptographic signing keys, certificates, and API tokens are stored in **GitHub Repository Secrets**:

#### Android Signing Secrets
- `ANDROID_KEYSTORE_BASE64`: Base64-encoded production `.jks` keystore file.
- `ANDROID_KEYSTORE_PASSWORD`: Keystore password.
- `ANDROID_KEY_ALIAS`: Key alias name.
- `ANDROID_KEY_PASSWORD`: Key alias password.
- `PLAY_STORE_SERVICE_ACCOUNT`: Base64-encoded Google Play Developer API service account JSON.

#### iOS Signing Secrets
- `APPLE_CERTIFICATE_BASE64`: Base64-encoded Apple Distribution Signing Certificate (`.p12`).
- `APPLE_CERTIFICATE_PASSWORD`: Password for `.p12` certificate.
- `APPLE_PROVISION_PROFILE_BASE64`: Base64-encoded App Store / TestFlight Provisioning Profile (`.mobileprovision`).
- `APP_STORE_CONNECT_KEY_ID`: App Store Connect API Key ID (e.g. `2X9R3AB8Z1`).
- `APP_STORE_CONNECT_ISSUER_ID`: App Store Connect Issuer UUID.
- `APP_STORE_CONNECT_API_KEY`: Base64-encoded `.p8` API key file.

---

### 3.3 Mobile Testing & Installation Flow

#### iOS Installation Mechanics:
1. **Developer Local Testing:** Plug iPhone via USB into Mac, enable `Settings → Privacy & Security → Developer Mode`, and run via Xcode (`⌘R`).
2. **Automated Beta Distribution (TestFlight):** GitHub Actions compiles the `.ipa` and uploads it to App Store Connect. Testers receive instant push notifications via the **Apple TestFlight** iOS app. Zero manual device UDID registration required.

#### Android Installation Mechanics:
1. **Automated Beta Distribution:** GitHub Actions builds debug/release `.apk` and uploads to **Firebase App Distribution** for instant internal team testing.
2. **Play Store Internal Track:** Release tags automatically publish signed `.aab` bundles to Google Play Console Internal Testing track.

---

## 4. Workflows Architecture & Automation Specs

```mermaid
flowchart TD
    GitPush["Git Commit / PR / Tag Push"] --> Router{"Repository / Event Target"}

    subgraph "Backend Deployment Pipeline (.github/workflows/backend-deploy.yml)"
        Router -->|"Backend Push"| BE_BUILD["Maven Compile (Java 25) & Test"]
        BE_BUILD --> BE_DOCKER["Build Multi-arch Docker Images"]
        BE_DOCKER --> BE_GHCR["Push Images to GHCR (ghcr.io/beehache/*)"]
        BE_GHCR --> BE_DEPLOY["Deploy to DigitalOcean (SSH / K8s Apply)"]
    end

    subgraph "DAST Security Verification Pipeline (.github/workflows/security-scan.yml) [Future]"
        Router -->|"PR / Security Audit"| SEC_ENV["Boot Ephemeral Compose Stack"]
        SEC_ENV --> SEC_SMOKE["Run scripts/smoke-test-phase0.sh"]
        SEC_SMOKE --> SEC_ZAP["OWASP ZAP DAST (API & Baseline Scans)"]
        SEC_ZAP --> SEC_GATE{"Security Gate (High/Med = Fail)"}
    end

    subgraph "Android Mobile Pipeline (.github/workflows/android-build.yml)"
        Router -->|"Mobile Push / Tag"| AND_SETUP["Setup Java 21 & Android SDK (ubuntu-latest)"]
        AND_SETUP --> AND_TEST["./gradlew :shared:test & spotlessCheck"]
        AND_TEST --> AND_BUILD["./gradlew :androidApp:bundleRelease"]
        AND_BUILD --> AND_SIGN["Sign AAB with Keystore Secret"]
        AND_SIGN --> AND_PLAY["Deploy to Google Play Console / Firebase"]
    end

    subgraph "iOS Mobile Pipeline (.github/workflows/ios-build.yml)"
        Router -->|"Mobile Push / Tag"| IOS_SETUP["Setup Java 21 & Xcode (macos-latest)"]
        IOS_SETUP --> IOS_CERT["Install .p12 Cert & .mobileprovision"]
        IOS_CERT --> IOS_KMP["./gradlew :shared:embedAndSignAppleFrameworkForXcode"]
        IOS_KMP --> IOS_BUILD["xcodebuild archive -project iosApp.xcodeproj"]
        IOS_BUILD --> IOS_IPA["Export Signed .ipa Package"]
        IOS_IPA --> IOS_TF["Upload to TestFlight via altool / Fastlane"]
    end
```

### 4.1 Branching Strategy: Trunk-Based Development (TBD)

All Alldare repositories (backend microservices, frontend SPAs, mobile applications, and infrastructure configurations) are developed strictly under **Trunk-Based Development (TBD)**:

1. **Single Authoritative Trunk (`master`):**
   * The `master` branch is the continuous source of truth and is maintained in an always-releasable state.
   * Long-lived branching models (such as GitFlow with long-standing `develop`, `release/*`, or `staging` branches) are prohibited.
2. **No Direct Commits to `master` (Protected Trunk):**
   * **Direct commits and direct pushes to `master` are strictly disallowed.**
   * All modifications must enter `master` through **Pull Requests (PRs)** using either **Rebase Merging** (for a clean linear git history) or **Merge Commits**.
   * Fast-forward rebasing ensures every commit on `master` represents a validated, passing build.
3. **Short-Lived Branches & Fast Integration:**
   * Developers create short-lived feature or fix branches (< 24–48 hours maximum lifetime) from `master`.
   * Branches are merged or rebased back into `master` promptly once automated CI checks pass. Large, sprawling branches that drift over weeks are strictly prohibited to prevent cross-service merge conflicts.
4. **GitHub-Enforced Branch Protection / Rulesets:**
   * Branch protection must be configured on `master` across all repositories with the following baseline:
     * **Require a pull request before merging:** Enabled (`required_approving_review_count: 0` for solo developer, $>0$ for team).
     * **Dismiss stale pull request approvals when new commits are pushed:** Enabled.
     * **Require status checks to pass before merging:** Enabled (must clear Maven verify, JaCoCo $\ge 80\%$, Testcontainers, and linter).
     * **Require linear history:** Enabled (enforces rebase or squash-merge semantics).
     * **Do not allow bypassing the above settings:** Enabled.
     * **Block force pushes (`Allow force pushes: false`):** Enabled.
     * **Block branch deletions (`Allow deletions: false`):** Enabled.
   * *Note on GitHub Repository Plans:* For private repositories, native GitHub Branch Protection and Repository Rulesets require **GitHub Pro** ($4/mo) or a **GitHub Team** organization plan (on GitHub Free personal accounts, branch protection is permitted exclusively on public repositories or enforced via `.github/workflows` validation gates).
5. **Broken Trunk Rule ("Stop the Line"):**
   * If automated tests or linting checks fail on `master`, resolving the broken trunk takes absolute priority over any new feature development.

### 4.2 Decoupling Deployment from Release via Feature Flags

Under Trunk-Based Development, code is deployed continuously to staging and production environments, but functionality is released to users on demand:

* **Dark Merges:** Incomplete, canary, or experimental features are merged into `master` and deployed to Droplets behind feature flags.
* **Control Plane Integration:** Using the [Unleash Feature Flag & Experimentation Engine](file:///home/ben/Projects/alldare/docs/architecture/feature_flag_experimentation_design.md), platform engineers toggle features, adjust percentage rollout sliders (0–100%), and restrict subscription tiers without cutting release branches or executing emergency redeployments.
* **Emergency Kill Switches:** Any regression or incident can be neutralized immediately by flipping the toggle in Unleash, propagating to microservices via in-memory polling and SSE events from `alldare-notifications`.

### 4.3 Automated Quality & Verification Gates

To ensure `master` remains stable and releasable at all times, every commit and pull request must clear automated quality gates prior to merge or deployment:

1. **Coverage Threshold ($\ge 80\%$ JaCoCo):** `mvn verify` in `alldare-parent-stateless` verifies code coverage across all active backend services (e.g. `alldare-podcasts` at 87%, `alldare-statistics` at 95%).
2. **Datastore Integration Testing:** Testcontainers spinning up real PostgreSQL and Valkey instances validate transactional flows and transactional outbox claims (`SELECT FOR UPDATE SKIP LOCKED`).
3. **Contract Verification:** OpenAPI specifications ([`alldare-mobile/api-contract.yaml`](file:///home/ben/Projects/alldare/alldare-mobile/api-contract.yaml)) validate API backward compatibility.
4. **Environment Manifest Validation:** Docker Compose profiles (`local`, `staging`, `prod`) are verified via `docker compose config` across `droplet-a-core` and `droplet-b-admin`.

### 4.4 Automated DAST Security Gate with OWASP ZAP (Active CI/CD Gate)

To ensure continuous security posture and enforce zero-trust network boundaries across the OpenResty edge proxy, Spring Boot microservices, and ClickHouse telemetry, automated **Dynamic Application Security Testing (DAST)** via **OWASP ZAP** is integrated into the verification and CI/CD pipelines.

#### Objectives & Security Audit Scope
1. **OpenResty Ingress & TLS Verification:** Audit edge proxy TLS configurations, CORS preflight boundaries, security response headers (`Strict-Transport-Security`, `Content-Security-Policy`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`), and cookie flags (`Secure`, `HttpOnly`, `SameSite`).
2. **Contract-Driven API Fuzzing:** Ingest the OpenAPI contract ([`alldare-mobile/api-contract.yaml`](file:///home/ben/Projects/alldare/alldare-mobile/api-contract.yaml)) into ZAP's API scanner (`zap-api-scan.py`) to systematically test route security with and without Bearer JWT tokens.
3. **Broken Access Control & IDOR Detection:** Verify that creator-scoped routes (e.g. `/api/v1/statistics/podcasts/{showId}/overview`, `/api/v1/podcasts/shows`) strictly reject unauthorized access attempts or IDOR parameter tampering.
4. **Information Disclosure Prevention:** Validate that backend 500 exceptions, bad SQL queries, or internal gRPC failures never leak raw Java stack traces, database schema details, or connection strings to clients.
5. **Automated CI/CD Quality Gate:** Automatically block builds and pull requests if **High** or **Medium** severity alerts (e.g. SQLi, auth bypass, IDOR, SSRF) are discovered.

#### Execution Architecture & Test Sequence
```
1. Boot Local / CI Stack       → docker compose -f docker-compose.phase0.local.yml up -d
2. Warmup & Seed State          → ./scripts/smoke-test-phase0.sh (verifies 31/31 passing)
3. Acquire Test JWT Token       → POST /api/v1/auth/login (mint temporary test Bearer token)
4. Execute ZAP DAST Container   → docker run ghcr.io/zaproxy/zaproxy:stable zap-api-scan.py
5. Parse Alert Thresholds       → Fail build if High or Medium alerts > 0; export HTML report
```

#### Active Implementation Artifacts
* **Runner Script:** [`scripts/security-scan-phase0.sh`](file:///home/ben/Projects/alldare/scripts/security-scan-phase0.sh) executing containerized ZAP API and baseline scans against OpenResty edge gateway and microservices.
* **Rules & Exemption Config:** [`.zap/rules.tsv`](file:///home/ben/Projects/alldare/.zap/rules.tsv) configuring alert thresholds and suppressing known local development artifacts (e.g. local self-signed certificate warnings).
* **CI/CD Workflow:** [`.github/workflows/security-scan.yml`](file:///home/ben/Projects/alldare/.github/workflows/security-scan.yml) running on pull requests targeting `master` and scheduled nightly audits.

---

## 5. Phased Infrastructure & Release Roadmap

| Phase | Milestone | Scope & Deliverables | Est. Cost |
| :--- | :--- | :--- | :--- |
| **Phase 1** | **Cloud Provisioning** | Create DO Account, provision DO Spaces bucket (`alldare-media`) + CDN, provision DO Managed Postgres 16 cluster. | ~$20 / mo |
| **Phase 2** | **Backend Staging (Option C)** | Provision initial 8 GB Droplet, deploy Docker Compose stack (Apache Kvrocks, Valkey 8.0, ClickHouse, microservices, Nginx Ingress). | ~$68 / mo |
| **Phase 3** | **Mobile Signing Setup** | Register Apple Developer ($99/yr) & Google Play ($25 one-time) accounts; generate keystores, `.p12` certs, and populate GitHub Secrets. | — |
| **Phase 4** | **CI/CD & Security Automation** | Commit `.github/workflows/backend-deploy.yml`, `android-build.yml`, `ios-build.yml`, and `security-scan.yml` (OWASP ZAP DAST scan). Verify automated TestFlight, Play Store, Droplet deploys, and security gating. | — |
| **Phase 5** | **Production Migration (Option B)** | Migrate backend mesh to DigitalOcean Kubernetes (DOKS) when platform traffic requires horizontal scaling. | ~$120+ / mo |

---

## 6. Financial Estimation: Operating Costs for Alldare

### 6.1 True One-Time Setup Costs (Paid Once Ever)

These are non-recurring registration fees required before initial developer distribution:

| Item | Description | Frequency | Cost |
| :--- | :--- | :--- | :--- |
| **Google Play Developer Account** | Registration fee for Google Play Store publishing & API tracks. | One-Time | **$25.00** |
| **Total True One-Time Setup Cost** | — | — | **$25.00** |

---

### 6.2 Yearly Recurring Non-Infrastructure Fees (Paid Annually)

These are required administrative and developer program fees paid once per year:

| Item | Description | Frequency | Cost |
| :--- | :--- | :--- | :--- |
| **Apple Developer Program** | iOS App Store distribution, TestFlight, & signing certificates. | Annual | **$99.00 / year** |
| **Domain Name Registration (`alldare.online` / `.com`)** | Core domain registration and DNS record management. | Annual | **~$12.00 / year** |
| **TLS / SSL Edge Certificates** | Automated Let's Encrypt / Cert-Manager TLS certificates. | Automated | **$0.00** (Free) |
| **Total Yearly Non-Infra Recurring Fees** | — | Annual | **~$111.00 / year** |

---

### 6.3 Monthly Infrastructure Operating Costs

#### Phase 1: Initial Launch (Option C Droplet Stack)
Optimized for ultra-lean bootstrap operations running 10 microservices, Apache Kvrocks, Valkey 8.0, ClickHouse, and OpenResty Ingress on a single high-performance DigitalOcean Droplet:

| Infrastructure Component | Specs & Provider | Monthly Cost |
| :--- | :--- | :--- |
| **Primary Droplet (Docker Host)** | 4 vCPU / 8 GB RAM / 160 GB NVMe (DigitalOcean Premium Droplet) | **$48.00** |
| **DO Managed PostgreSQL 16** | 1 vCPU / 1 GB RAM / 10 GB Storage (Dev Database Cluster) | **$15.00** |
| **DO Spaces S3 + CDN** | 250 GB Storage + 1 TB Outbound CDN Data Transfer | **$5.00** |
| **DO Container Registry (DOCR)** | Basic Tier — 5 GB Image Storage with vulnerability scanning | **$5.00** |
| **Total Monthly Infrastructure Operating Cost (Phase 1)** | **Full-Stack Cloud Footprint** | **$73.00 / month** |

#### Phase 2: Scale Phase (Option B DOKS Kubernetes)
Target architecture when user traffic requires horizontal pod auto-scaling, dynamic JVM RAM pooling, and multi-node high availability:

| Infrastructure Component | Specs & Provider | Monthly Cost |
| :--- | :--- | :--- |
| **DOKS Kubernetes Cluster** | 2× Worker Nodes (`s-2vcpu-4gb` @ $24/node — Control Plane is Free) | **$48.00** |
| **DO Managed PostgreSQL 16** | Primary Managed Database (or $30/mo for High-Availability Standby Node) | **$15.00 – $30.00** |
| **DO Block Storage Volumes** | 50 GB Persistent Volumes for ClickHouse & Apache Kvrocks PVCs | **$5.00** |
| **DO Managed Load Balancer** | Dedicated HTTPS / TLS Load Balancer for Kubernetes Ingress | **$12.00** |
| **DO Spaces S3 + CDN (Scaled)** | Scaled storage & media CDN bandwidth | **$10.00** |
| **DO Container Registry (DOCR)** | Basic Tier container storage | **$5.00** |
| **Total Monthly Infrastructure Operating Cost (Phase 2)** | **Production Kubernetes Footprint** | **$95.00 – $110.00 / month** |

---

### 6.4 Total Annual Operating Cost Calculations

Below are the total calculated operating budgets for a complete 12-month operating cycle under three operational growth scenarios:

#### Scenario A: Full Year 1 on Phase 1 (Initial Launch - Option C Droplet Stack)
- **12 Months Cloud Infrastructure ($73.00/mo × 12):** $876.00
- **Yearly Non-Infra Fees (Apple Dev + Domain):** $111.00
- **Year 1 Operational Total:** **$987.00 / year** (~$82.25/mo equivalent)
- **Year 1 Total (Including $25 One-Time Google Fee):** **$1,012.00 (Year 1 Grand Total)**
- **Subsequent Years (Years 2+):** **$987.00 / year**

#### Scenario B: 6 Months Phase 1 (Launch) + 6 Months Phase 2 (Scaled DOKS - Option B)
- **First 6 Months (Phase 1 @ $73.00/mo):** $438.00
- **Next 6 Months (Phase 2 DOKS @ $95.00/mo):** $570.00
- **12-Month Cloud Infrastructure Subtotal:** $1,008.00
- **Yearly Non-Infra Fees (Apple Dev + Domain):** $111.00
- **Year 1 Operational Total:** **$1,119.00 / year** (~$93.25/mo equivalent)
- **Year 1 Total (Including $25 One-Time Google Fee):** **$1,144.00 (Year 1 Grand Total)**

#### Scenario C: Full Year on Phase 2 (Scaled DOKS Kubernetes - Option B)
- **12 Months Cloud Infrastructure ($95.00/mo × 12):** $1,140.00
- **Yearly Non-Infra Fees (Apple Dev + Domain):** $111.00
- **Annual Operational Total (Full K8s):** **$1,251.00 / year** (~$104.25/mo equivalent)

---

### 6.5 Variable Usage-Based External Costs

These costs scale directly with user growth and active engagement:

- **SMS OTP Registrations (Twilio / TeleSign):** ~$0.0079 per SMS verification (~$7.90 per 1,000 mobile number registrations).
- **Payment Processing (Stripe for Alldare+ Subscriptions):** 2.9% + $0.30 per transaction (deducted automatically from subscription revenue).
- **Ad Platform Infrastructure (AdButler / Ad Server SaaS):** Usage-based platform fee offset directly by ad revenue generated from free tier users.

---

## 7. Pre-Public Launch Security & Operational Readiness

Prior to opening public DNS and promoting traffic to the production cluster, all items in the Master Pre-Launch Checklist must be verified:

> [!IMPORTANT]
> Refer to the complete task tracking document: [Master Pre-Public Launch Security & Operational Checklist](./pre_launch_checklist.md).
>
> Critical launch gates include:
> - **Inbound Identity Header Sanitization & Spoof Detection:** OpenResty edge logging and automatic dropping of spoofed `X-User-Id` / `X-User-Roles` headers with security event streaming to Loki.
> - **Gateway Defense-in-Depth Secret (`GATEWAY_INTERNAL_SECRET`):** Shared secret validation between edge and internal services.
> - **OWASP ZAP DAST Verification:** Zero HIGH/CRITICAL penetration test vulnerabilities.
> - **Automated Managed Backups:** Verified daily PostgreSQL snapshot restoration test.


