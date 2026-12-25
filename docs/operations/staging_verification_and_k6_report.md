# Ephemeral Dual-Droplet Staging Verification & Intra-VPC `k6` Load Benchmark Report

> [!NOTE]
> **Historical Run & Ephemeral Addressing:** This report records the November 27, 2026 verification run (8 Vitest suites / 31 assertions prior to Suites 09–11; the staging suite now covers **11 suites / 45 tests**). All staging droplets referenced below have been destroyed, and ephemeral public/VPC/Tailscale IP addresses have been redacted.

**Date:** November 27, 2026  
**Region / VPC:** DigitalOcean `nyc3` / `harborline-vpc-nyc3`  
**Topology:** Dual-Droplet Core + Air-Gapped Staff Admin Enclave + Ephemeral `nyc3` `k6` Load Generators  
**GHCR Image Build Status:** **17 / 17** `master` container images rebuilt & verified (`0` failures)

---

## 1. Provisioned Cloud Topology

| Resource | Specification | Addressing | Verified Status |
| :--- | :--- | :--- | :--- |
| **Droplet A (`harborline-staging`)** | `s-4vcpu-8gb` (20 containers, `576M` stateful ceiling) | Public `<ephemeral-public-ip>`, VPC `<droplet-a-vpc-ip>`, Tailscale `<droplet-a-tailscale-ip>` | **20 / 20 Healthy (`0` restarts, `0` OOM kills)** |
| **Droplet B (`harborline-admin-staging`)** | `s-2vcpu-4gb` (9 containers) | VPC `<droplet-b-vpc-ip>` (0 open public ports), Tailscale `<droplet-b-tailscale-ip>` | **9 / 9 Healthy** |
| **Managed PostgreSQL 16** | 1 vCPU / 1 GB RAM | `10/10` staging DBs (`:25060` Flyway) + `10/10` PgBouncer transaction pools (`:25061`) | **Active** |
| **DO Spaces & CDN** | `harborline-media-staging` (`nyc3`) | `harborline-media-staging.nyc3.cdn.digitaloceanspaces.com` | **Active (CORS, Lifecycle, Live MP3 Stream)** |
| **Ephemeral `k6` Load Nodes** | `s-2vcpu-4gb` (`ubuntu-24-04-x64`) | VPC `<load-gen-vpc-range>` (`harborline-load-gen-*`) | **Auto-Destroyed (\$0.00/hr)** |

---

## 2. Automated Functional Verification (`31 / 31` Passed — `100.00%` Across All 8 Suites)

Both previously-blocking backend bugs (`BeeHache/harborline-podcasts#15` and `BeeHache/harborline-auth#31`) were verified live against the rebuilt GHCR `:latest` images via [run-staging-tests.sh](../../scripts/testing/run-staging-tests.sh):
* **Phone OTP User Provisioning (`harborline-auth#31`):** Fresh Phone OTP signup (`+14155557301` $\rightarrow$ `phone_9caa2c81deb0`) minted JWT with `roles: "USER"`, provisioned `/api/v1/profiles/me` (`HTTP 200 OK` on Attempt 1), and passed Stripe webhook entitlement promotion end-to-end.
* **Strategy B HTTPS CDN Streaming Proxy (`harborline-podcasts#15`):** Uploaded a `256 KB` MP3 fixture to `harborline-media-staging.nyc3.cdn.digitaloceanspaces.com/public/load-benchmark.mp3` and verified live HTTPS audio streaming (`262,144` bytes transferred with `0` TLS or keep-alive stalls).

| Suite | Scope | Passed / Total | Key Verification |
| :--- | :--- | :---: | :--- |
| **01 — Health & JWKS** | Edge `/health`, RS256 `/oauth2/jwks`, internal `/actuator` block | **3 / 3** | Cloudflare Full Strict SSL + `X-Request-ID` |
| **02 — Multi-Tenant Isolation** | Cross-tenant show/episode mutation & delete guards | **6 / 6** | Strict `403 Forbidden` tenant isolation |
| **03 — Subscription & Billing** | Stripe Checkout, Customer Portal, webhook tier sync | **3 / 3** | Phone OTP user promoted to `CREATOR_PRO` via webhook (`2.85s`) |
| **04 — Podcast Syndication** | Public RSS 2.0, Atom 1.0, `Accept-Ranges: bytes` stream probe | **3 / 3** | Valid iTunes XML + `<enclosure>` + `421ms` stream probe |
| **05 — Media Library Storage** | Presigned S3 upload URLs, Media Library query, tenant path guard | **4 / 4** | DO Spaces SigV4 presigner + `401`/`400` guards |
| **06 — Analytics Telemetry** | ClickHouse summary, trending hashtags, trending creators | **4 / 4** | ClickHouse 24.8 OLAP queries + `401` guard |
| **07 — Web UI & Security Headers** | Apex SPA, Publisher SPA, HSTS/CSP/`X-Frame-Options` | **4 / 4** | Full defense-in-depth header compliance |
| **08 — Droplet B Staff Admin** | Admin Gateway, Admin API, Unleash `/flags/`, Audit Logs | **4 / 4** | Verified over Tailscale WireGuard (`<droplet-b-tailscale-ip>`) |

---

## 3. Intra-VPC `nyc3` `k6` Load Benchmark Results

Load was generated via [run-staging-load-test.sh](../../scripts/cloud/run-staging-load-test.sh) from dedicated ephemeral `s-2vcpu-4gb` droplets inside `harborline-vpc-nyc3` targeting Droplet A's private VPC IP (`http://<droplet-a-vpc-ip>`, `Host: podcasts-staging.harborline.social`) against seeded show `k6-live-stream-4715` and live `256 KB` DO Spaces CDN MP3 episode `f9c12c31-345b-4bec-9785-9d6d4e892bd6`.

| Scenario | Concurrency / Rate | Total Requests | Data Delivered | HTTP Failures | Check Pass Rate | Latency (`med` / `p95`) | Container OOM / Restarts |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **`rate-limit-burst.js`** | `300 req/s` (30s) | **`9,001`** (`300.0/s`) | `6.6 MB` | **`0.00%`** (`0`) | **`100.00%`** (`18,002/18,002`) | **`1.43 ms` / `7.76 ms`** | **`0` / `0`** |
| **`rss-syndication.js`** | `100 VUs` (2m) | **`18,064`** (`149.9/s`) | `49 MB` XML | **`0.00%`** (`0`) | **`100.00%`** (`36,128/36,128`) | **`375.55 ms` / `1.12 s`** | **`0` / `0`** |
| **`stepped-streaming.js`** | `50 -> 250 -> 500 VUs` (7m) | **`12,793`** (`30.2/s`) | **`1.2 GB`** Audio + XML | **`0.02%`** (`3`) | **`99.97%`** (`25,580/25,586`) | `8.99 s` / `21.79 s` (at 500 VUs) | **`0` / `0`** |

### Local HTML & JSON Benchmark Reports
* **Edge Burst (`300 req/s` — ALL SLOs PASSED):** [rate-limit-burst-report.html](../../tests/load/reports/rate-limit-burst-report.html) | [rate-limit-burst-metrics.json](../../tests/load/reports/rate-limit-burst-metrics.json)
* **Live RSS 2.0 Syndication (`100 VUs`, `150 req/s`):** [rss-syndication-report.html](../../tests/load/reports/rss-syndication-report.html) | [rss-syndication-metrics.json](../../tests/load/reports/rss-syndication-metrics.json)
* **Live Strategy B HTTPS CDN Audio Streaming (`500 VUs`, `1.2 GB`):** [stepped-streaming-report.html](../../tests/load/reports/stepped-streaming-report.html) | [stepped-streaming-metrics.json](../../tests/load/reports/stepped-streaming-metrics.json)

> [!TIP]
> **500-VU Streaming Capacity Insight:** Across `12,793` requests and **`1.2 GB`** of live HTTPS DO Spaces CDN byte-range audio transfers at up to **500 concurrent VUs**, `harborline-podcasts` (`576M` cgroup limit, `1.00` vCPU) maintained **`99.98%` HTTP reliability (`0.02%` error rate, well below the `< 1%` SLO) and `0` OOM kills / `0` restarts**. Latency rose under the 250–500 VU spike because [PodcastStreamProxyService.java](../../harborline-podcasts/src/main/java/online/harborline/podcasts/service/PodcastStreamProxyService.java) opens a new synchronous outbound `SSLSocket` TLS handshake per chunk on Tomcat's default `200`-thread servlet pool (`server.tomcat.threads.max=200`), queueing the remaining 300 VUs. Enabling Spring Boot virtual threads (`spring.threads.virtual.enabled=true`) or migrating the upstream fetch to a pooled `HttpClient` / OpenResty slice cache will eliminate thread-pool queueing at 500+ concurrent streams.

---

## 4. Merged Pull Requests & Golden Snapshot Inventory

* **Merged Pull Requests Verified Live on Staging:**
  * `BeeHache/harborline-podcasts#15` — JSSE `HTTPS` endpoint identification (`SSLParameters.setEndpointIdentificationAlgorithm("HTTPS")`), bounded `Content-Length` reads, and `502 Bad Gateway` response reset.
  * `BeeHache/harborline-auth#31` — Transactional `provisionPhoneUser` assigning `ROLE_USER`, creating `User`/`AccountIdentity`, and publishing `AccountCreatedEventProto`.
  * `BeeHache/harborline-infrastructure#41` — Explicit Flyway `:25060` credentials, `576M` stateful JVM memory ceilings, Unleash DO SSL, and Phase 0 Compose YAML deduplication.
  * `BeeHache/harborline#88`, `BeeHache/harborline#89`, & `BeeHache/harborline#90` — Intra-VPC `nyc3` `k6` load orchestrator, UFW synchronization, Docker volume report permissions, and `DPkg::Lock::Timeout=120` cloud-init package lock guard.
* **Updated Golden Snapshots & Teardown (\$0.00/hr Compute Billing):**
  * Core Platform (`Droplet A`): `harborline-staging-golden-20261127-130957` (`ID: 256694283`, credential-scrubbed, pre-loaded with all 17 refreshed `:latest` images).
  * Staff Admin Enclave (`Droplet B`): `harborline-admin-staging-golden-20261127-130816` (`ID: 256694256`, credential-scrubbed, pre-loaded with refreshed admin `:latest` images).
