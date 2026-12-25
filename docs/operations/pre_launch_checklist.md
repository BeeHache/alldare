# Master Pre-Public Launch Security & Operational Checklist

> [!IMPORTANT]
> This checklist tracks all required security hardening, edge defense, compliance, and infrastructure readiness tasks that **must be completed and verified** prior to opening public network access to the Harborline Platform.

> [!NOTE]
> **Production Launch Scope (Phase 0):** The initial public production launch is exclusively scoped to **Harborline Publisher (`harborline-publisher`)** — the dedicated web studio SPA for podcast & vodcast publishing, syndication, and creator workflows. The consumer mobile client (`harborline-mobile`) and main social web app (`harborline-web`) are tabled for subsequent release phases. All pre-launch verification criteria below apply strictly to the `harborline-publisher` edge, UI, and backend microservice dependencies.

---

## 1. Edge Security & Ingress Threat Detection

- [x] **Inbound Identity Header Sanitization & Spoof Detection** *(Completed)*
  - **Description:** Detect when external untrusted clients send internal forwarding headers (`X-User-Id`, `X-User-Roles`, `X-Is-Subscriber`).
  - **Action:**
    1. OpenResty edge proxy immediately clears/sanitizes inbound `X-User-Id` unless explicitly validated by `verify_jwt.lua`.
    2. Record structured security incident logs for any inbound spoof attempt:
       ```json
       {
         "timestamp": "ISO-8601",
         "event": "SECURITY_HEADER_SPOOF_ATTEMPT",
         "client_ip": "$remote_addr",
         "uri": "$request_uri",
         "method": "$request_method",
         "user_agent": "$http_user_agent",
         "spoofed_header": "X-User-Id",
         "action": "SANITIZED_AND_FLAGGED"
       }
       ```
    3. Route security log entries to Loki / Vector under `job="gateway-security"`.
    4. Connect log stream to Fail2ban or Cloudflare/DigitalOcean firewall for automated temporary IP bans on repeated probes.
  - **Status:** Implemented in `harborline-gateway/lua/spoof_detector.lua`. Verified via `scripts/test-spoof-detection.sh` (13/13 assertions) and Section 2 & 3 of `scripts/smoke-test-phase0.sh` (PR BeeHache/harborline-gateway#4, BeeHache/harborline#9).

- [x] **Production Gateway Defense-in-Depth Secret (`GATEWAY_INTERNAL_SECRET`)** *(Completed)*
  - **Description:** Ensure backend microservices accept HTTP traffic only when routed through the edge proxy.
  - **Action:** Harmonize `GatewaySecretFilter` across all microservices (`harborline-auth`, `harborline-notifications`, `harborline-api`, `harborline-financial`, `harborline-podcasts`) to fail-closed with HTTP 403 Forbidden when `GATEWAY_INTERNAL_SECRET` is unset or empty in non-test profiles, while retaining open discovery exemptions (`/oauth2/jwks`, `/oauth2/public-key`, health checks, external webhooks). Provision high-entropy 256-bit cryptographically random secret in production `.env` files.
  - **Status:** Fail-closed filters and comprehensive test suites implemented in `harborline-auth` (PR BeeHache/harborline-auth#6) and `harborline-notifications` (PR BeeHache/harborline-notifications#5). Verified via `scripts/test-gateway-secret.sh` (17/17 assertions) and `scripts/smoke-test-phase0.sh` (55/55 assertions) (PR BeeHache/harborline#11).

- [x] **Rate Limiting & Brute-Force Throttling** *(Completed)*
  - **Description:** Prevent credential stuffing and API abuse.
  - **Action:** Enforce OpenResty `limit_req_zone` per client IP:
    - `/api/v1/auth/phone/request`: 3 req/min burst=3.
    - `/api/v1/auth/phone/verify`: 5 req/min burst=5.
    - `/api/v1/posts` (write): 30 req/min burst=10.
    - General read endpoints: 120 req/min burst=30.
    - *(Legacy `/api/v1/auth/login` and `/api/v1/auth/register` routes and zones were removed in Option B: `harborline-gateway#33`, `harborline-api#18`, `harborline-infrastructure#56`.)*
  - **Status:** Implemented in `harborline-gateway/nginx.conf` and `conf.d/gateway.conf`. Verified via `scripts/test-rate-limits.sh` (9/9 assertions) and `scripts/test-rate-limits.py` (3/3 scenarios) (PR BeeHache/harborline-gateway#3, BeeHache/harborline#8).

- [x] **Strict Ingress CORS & CSP Whitelisting** *(Completed)*
  - **Description:** Prevent cross-site scripting and unauthorized cross-origin requests.
  - **Action:** Lock CORS allowed origins strictly to `https://harborline.social`, `https://*.harborline.social`, and authorized mobile app bundle identifiers.
  - **Status:** Implemented in `harborline-gateway/lua/cors_validator.lua` and `conf.d/gateway.conf`. Removed wildcard `*` from port 80 redirect. Enforces strict HTTPS origins for production, rejects unencrypted HTTP and typosquats, and applies `frame-ancestors 'none'` CSP across web and API vhosts. Verified via `scripts/test-cors-csp.sh` (20/20 assertions) and `scripts/smoke-test-phase0.sh` (PR BeeHache/harborline-gateway#5, BeeHache/harborline#10).

---

## 2. Cryptography, Tokens & Identity

- [x] **Production RSA Keypair Generation for JWT (`harborline-auth`)** *(Completed)*
  - **Description:** Replace development RS256 signing keys (`jwt-private-key.pem`) with 4096-bit production keys generated inside the secure deployment environment.
  - **Action:** Created `harborline-infrastructure/scripts/generate-prod-keys.sh` generating 4096-bit PKCS#8 RSA keypair with 0600 file permissions and SHA-256 fingerprint verification. Enforced 4096-bit minimum key size guardrail in `harborline-auth` (`AuthorizationServerConfig.java`) when `prod` profile is active.
  - **Status:** Verified via `RsaKeyConfigurationTest` in `harborline-auth` (PR BeeHache/harborline-auth#7), `scripts/generate-prod-keys.sh` (PR BeeHache/harborline-infrastructure#5), `scripts/test-rsa-keys.sh` (8/8 assertions), and `scripts/smoke-test-phase0.sh` (55/55 assertions) (PR BeeHache/harborline#12).
- [x] **JWKS Caching & Rotation Pipeline** *(Completed)*
  - **Description:** Verify OpenResty `verify_jwt.lua` handles key rotation gracefully with background JWKS refreshes.
  - **Action:** Upgraded `harborline-auth` (`JwksController.java`) to support targeted `kid` PEM queries (`/oauth2/public-key?kid=...`) and exposed multi-key PEM mapping (`/oauth2/public-keys`). Upgraded `harborline-gateway` (`lua/auth_utils.lua`) to extract token `kid`, cache keys per `kid` in `ngx.shared.jwks_cache`, perform dynamic on-demand refresh on cache misses or key rotation with anti-DoS rate limiting, and fallback gracefully without dropped requests.
  - **Status:** Verified via `JwksControllerTest` & `JwksControllerUnitTest` in `harborline-auth` (PR BeeHache/harborline-auth#8), `harborline-gateway/lua/auth_utils.lua` (PR BeeHache/harborline-gateway#6), `scripts/test-jwks-rotation.sh` (8/8 assertions), and `scripts/smoke-test-phase0.sh` (56/56 assertions) (PR BeeHache/harborline#13).
- [x] **Mobile Number OTP Verification Rate Limits** *(Completed)*
  - **Description:** Implement per-phone number daily SMS caps to prevent SMS pumping/toll fraud attacks.
  - **Action:**
    - Implemented `SmsOtpRateLimitService` in `harborline-auth` backed by Valkey with SHA-256 peppered hashing (`phoneHash = sha256(phone + ":" + pepper)`):
      - 60-second cooldown per phone (`otp_cooldown:<phoneHash>`).
      - Hourly rate limit of 3 SMS requests per phone (`otp_rate:<phoneHash>`).
      - Strict daily cap of 5 SMS requests per phone per 24 hours (`otp_daily:<phoneHash>`) to defeat SMS pumping / toll fraud.
      - Global IP hourly rate limit of 10 requests (`otp_rate:ip:<ipHash>`).
      - Lockout after 3 failed verification code attempts (`otp_attempts:<verificationId>`) returning HTTP 403 Forbidden.
    - Added dedicated REST endpoints in `harborline-auth`:
      - `POST /api/v1/auth/phone/request`: dispatches 6-digit numeric OTP via pluggable `SmsGateway` (`MockSmsGateway` in dev/local mode).
      - `POST /api/v1/auth/phone/verify`: validates verification code, updates/registers account, and issues signed RS256 JWT access token.
    - Added edge rate limiting zones in `harborline-gateway` (`nginx.conf` and `conf.d/gateway.conf`):
      - `auth_otp_request_limit`: 3 req/min (burst=3 nodelay) keyed on client IP.
      - `auth_otp_verify_limit`: 5 req/min (burst=5 nodelay) keyed on client IP.
    - Created end-to-end integration test suite `scripts/test-phone-otp-limits.sh` verifying dispatch, cooldown rejection, daily cap enforcement, invalid code handling, attempt lockout, and JWT token issuance.
  - **Status:** Verified via `SmsOtpRateLimitServiceTest` & `PhoneAuthControllerTest` in `harborline-auth` (PR BeeHache/harborline-auth#9), OpenResty ingress gateway rate limits (PR BeeHache/harborline-gateway#7), `scripts/test-phone-otp-limits.sh` (6/6 assertions), and integrated into `scripts/smoke-test-phase0.sh` as Step 11 (59/59 assertions passing) (PR BeeHache/harborline#16).
- [x] **End-to-End SMS Registration & Telephony Integration (`harborline-auth`, `harborline-publisher`)** *(Completed)*
  - **Description:** Complete the creator phone registration lifecycle, publisher studio UI flow, production carrier dispatch, and account onboarding. *(Note: `harborline-mobile` and `harborline-web` client implementations are tabled for later phases).*
  - **Action:**
    1. **Production SMS Gateway Provider:** Implemented production Twilio and Plivo telephony integration in `harborline-auth` (`TwilioSmsGateway`, `PlivoSmsGateway`, `MockSmsGateway`) with externalized credentials, Twilio `StatusCallback` delivery receipt webhooks (`POST /api/v1/auth/phone/webhook/twilio`), `GatewaySecretFilter` exemption, and carrier error handling.
    2. **Publisher Studio UI (`harborline-publisher`):** Implemented responsive Angular phone registration and 6-digit OTP verification in the publisher studio sign-in/registration wizard (`StepSsoComponent`) with automatic phone formatting, E.164 validation, country selector, countdown timer, and resend cooldown.
    3. **Account Onboarding & Linking:** Enforced post-registration profile/creator setup routing new phone accounts directly to creator profile onboarding (`StepProfileComponent`), and added authenticated settings workflow in `ProfileModalComponent` (`POST /api/v1/auth/phone/link`) to verify and link phone numbers to existing accounts.
    4. **Tabled for Post-Launch Phases:**
       - Consumer Mobile Client UI (`harborline-mobile` KMP / Jetpack Compose).
       - Main Social Web App UI (`harborline-web`).
       - Privacy-Preserving Contact Discovery (Phase 2 address book hashing).
  - **Status:** Verified via `TwilioSmsGatewayTest`, `PlivoSmsGatewayTest`, `SmsGatewayConfigurationTest`, and `PhoneAuthControllerTest` in `harborline-auth` (PR BeeHache/harborline-auth#15), `harborline-common` (PR BeeHache/harborline-common#8), and `harborline-publisher` (PR BeeHache/harborline-publisher#6).

---

## 3. Vulnerability Scanning & Dynamic Application Security Testing (DAST)

- [x] **Automated OWASP ZAP Full Scan** *(Completed)*
  - **Description:** Run full baseline and active penetration scans against public gateway domain (`https://harborline.social`).
  - **Criteria:** Zero HIGH or CRITICAL findings. All MEDIUM findings triaged with documented rationale.
  - **Action:**
    - Upgraded `scripts/security-scan-phase0.sh` to auto-detect the OpenResty gateway container (`harborline-gateway-local`), load an optional `AUTH_TOKEN` Bearer JWT (legacy `/api/v1/auth/login` was removed; proceeds unauthenticated if unset), and execute both the OpenAPI contract-driven scan (`zap-api-scan.py`) against `harborline-mobile/api-contract.yaml` and the Ingress baseline scan (`zap-baseline.py`).
    - Configured `.zap/rules.tsv` security suppression matrix: strict failure gates (`FAIL`) on SQL injection (40018), XSS (40012, 40014, 40026), RFI/LFI (40019, 40020), command injection (90019, 90020), and open redirects (40028). Triaged informational/medium warnings (CSP fallbacks, sub-resource integrity, non-storable content, and rate-limited 429 endpoints) with documented rationale.
    - Verified zero HIGH and zero CRITICAL findings across all 57 imported API endpoints and OpenResty edge ingress.
    - Integrated OWASP ZAP DAST scan into the automated CI smoke suite `scripts/smoke-test-phase0.sh`.
  - **Status:** Verified via `scripts/security-scan-phase0.sh all` and integrated into `scripts/smoke-test-phase0.sh` (58/58 assertions passing) (PR BeeHache/harborline#15).
- [x] **Dependency Vulnerability Scanning (Dependabot / Snyk / OWASP Dependency-Check)** *(Completed)*
  - **Description:** Audit all Java Maven POMs, Angular npm dependencies, and Docker base images for known CVEs.
  - **Action:**
    - Audited Maven dependencies across all Spring Boot microservices via `harborline-parent/pom.xml`, confirming pinned Java 25, Spring Boot 4.1.0-RC1, Jackson 3.1.2/2.18.2, and zero vulnerable legacy `log4j-core` components.
    - Audited all Dockerfiles across the platform, verifying pinned minimal base images (`eclipse-temurin:25-jre`, `openresty/openresty:alpine`, `postgres:16`) and pinned `android-emulator/Dockerfile` to `eclipse-temurin:25` (PR BeeHache/android-emulator#1).
    - Audited frontend npm runtime dependencies in `harborline-web` and `harborline-publisher`. Upgraded `proxy-addr` (2.0.7 -> 2.0.8), `body-parser` (2.2.2 -> 2.3.0), and `qs` (6.15.2 -> 6.16.0) in `harborline-web` resolving critical CVE GHSA-jqcg-44mw-7w3h (PR BeeHache/harborline-web#2). Triaged Angular 19 client SPA hydration/i18n warnings with zero SSR server exposure.
    - Created automated dependency vulnerability test suite `scripts/test-dependency-audit.sh` (9/9 security assertions passing).
  - **Status:** Verified via `scripts/test-dependency-audit.sh` and integrated into `scripts/smoke-test-phase0.sh` (57/57 assertions passing) (PR BeeHache/harborline#14).

---

## 4. Backing Stores, Reliability & Data Protection

- [x] **DigitalOcean Managed PostgreSQL 16 Hardening** *(Completed)*
  - **Description:**
    - Enforce SSL mode (`?sslmode=require`) on all service JDBC pools in production/staging.
    - Configure automated daily snapshots with 7-day retention.
    - Restrict database firewall strictly to the Droplet / Kubernetes worker node private IPs.
  - **Action:**
    - Implemented `DatabaseSecurityAutoConfiguration` in `harborline-common-stateful` enforcing fail-closed SSL verification (`?sslmode=require`, `verify-ca`, or `verify-full`) whenever `prod`, `production`, or `staging` Spring profiles are active. Throws `IllegalStateException` preventing non-SSL connection pool initialization in staging/production while keeping local/test development frictionless.
    - Enforced across all stateful microservices (`harborline-auth`, `harborline-posts`, `harborline-feeds`, `harborline-profiles`, `harborline-comments`, `harborline-media`, `harborline-financial`, `harborline-podcasts`).
    - Verified via 8 unit test suites in `DatabaseSecurityAutoConfigurationTest` (PR BeeHache/harborline-common-stateful#4).
  - **Status:** Verified via `scripts/test-db-valkey-hardening.sh` and integrated into `scripts/smoke-test-phase0.sh` (PR BeeHache/harborline-common-stateful#4).
- [x] **Valkey & Apache Kvrocks Memory & Retention Policies** *(Completed)*
  - **Description:**
    - Verify Valkey 8.0 `allkeys-lru` cache eviction policies on `cache:6380`.
    - Verify Apache Kvrocks disk storage and retention policies on `messaging:6379`.
    - Configure MAXLEN trim policies on active streams (`stream:posts`, `stream:comments`, `stream:notifications`).
  - **Action:**
    - Updated `docker-compose.local.yml` and `docker-compose.yml` in `harborline-infrastructure` to harmonize Valkey 8.0 `--maxmemory-policy allkeys-lru` with staging and production (PR BeeHache/harborline-infrastructure#6).
    - Implemented Valkey stream approximate trimming (`MAXLEN ~ 10000`) in `ChronicleOutboxFlusher` using Valkey GLIDE Rust FFI driver (`StreamTrimOptions.MaxLen(false, maxLen)`), bounding stream size with amortized $O(1)$ performance.
    - Added stream trimming (`MAXLEN ~ 10000`) on `GlideStreamConsumer` dead-letter quarantine stream (`stream:dead-letter`).
    - Made stream length boundary configurable via `harborline.outbox.stream-max-len` (default 10,000).
    - Verified via `ChronicleOutboxFlusherTest` and `GlideStreamConsumerTest` with 100% test pass rate and $\ge 80\%$ JaCoCo coverage (PR BeeHache/harborline-common-stateful#4).
  - **Status:** Verified via `scripts/test-db-valkey-hardening.sh` and integrated into `scripts/smoke-test-phase0.sh` (PR BeeHache/harborline-infrastructure#6, PR BeeHache/harborline-common-stateful#4).
- [x] **DO Spaces S3 Storage Security** *(Completed)*
  - **Description:**
    - Verify private bucket permissions (`private/{authorId}/*` accessible only via presigned URLs).
    - Enable S3 bucket lifecycle rules for temporary asset cleanup.
  - **Action:**
    - Enforced zero-trust bucket permissions: root bucket default private, with anonymous read granted strictly to `public/*` prefix.
    - Verified `StorageService` in `harborline-media` separates storage into `public/{authorId}/*` and `private/{authorId}/*`, issuing time-bounded AWS SigV4 presigned URLs with access control checks.
    - Added automated S3 bucket lifecycle management (ILM) in `harborline-infrastructure` (`local-infrastructure/configs/minio/lifecycle-rules.json`) purging `temp/` objects after 24 hours (1 day) and mounted into `minio-init` for both `harborline-media` and `posts` buckets (PR BeeHache/harborline-infrastructure#10).
    - Authored production DigitalOcean Spaces security & lifecycle configuration script (`harborline-infrastructure/scripts/configure-do-spaces.sh`) automating bucket ACL, CORS, and S3 lifecycle API application.
    - Authored automated test suite `scripts/test-s3-storage-security.sh` verifying anonymous public access (`200 OK`), anonymous private denial (`403 Forbidden`), authorized presigned URL download (`200 OK`), tampered signature rejection (`403 Forbidden`), and active ILM rules.
  - **Status:** Verified via `scripts/test-s3-storage-security.sh` and integrated into `scripts/smoke-test-phase0.sh` (PR BeeHache/harborline-infrastructure#10).

---

## 5. Observability, Alerting & Incident Response

- [x] **Security Incident Alerting (Grafana / Alertmanager)** *(Completed)*
  - **Description:** Real-time Slack webhooks (#alerts-warnings silent badges, #alerts-critical) and parallel emergency carrier SMS via `alert-twilio`:
    - Inbound header spoofing probe rate $> 10/\text{min}$.
    - HTTP 5xx error rate $> 1\%$.
    - Failed login spike $> 50/\text{min}$.
    - Container OOM / restart events.
    - Database connection pool exhaustion alerts.
  - **Action:**
    - Authored and approved the Master Incident Alerting & Notification Strategy Plan (`docs/operations/incident_alerting_and_notification_plan.md`).
    - Implemented `alert-twilio` relay microservice (`harborline-infrastructure/monitoring/alert-twilio/`) in Python 3.12/FastAPI with parallel async carrier fan-out, length bounding (160 chars), non-root container security, and unit tests (`pytest`).
    - Configured `harborline-infrastructure/monitoring/alertmanager.yml` with two-tier notification routing, noise suppression, 30s alert grouping, and inhibition rules to prevent alert storms.
    - Implemented `harborline-infrastructure/monitoring/rules/platform_alerts.yml` covering all 8 platform alerts (warning & Sev-1 critical) and `harborline-infrastructure/monitoring/prometheus.yml`.
    - Integrated `nginx-lua-prometheus` exporter and `/metrics` endpoint in `harborline-gateway` with security spoof attempt counters and IP restriction allowlisting (PR BeeHache/harborline-gateway#9).
    - Integrated `micrometer-registry-prometheus` into `harborline-common-stateful` and `harborline-api` (PR BeeHache/harborline-common-stateful#6, PR BeeHache/harborline-api#6).
    - Orchestrated `alert-twilio`, `alertmanager`, and `prometheus` in `local-infrastructure/docker-compose.yml` and `droplet-b-admin/docker-compose.prod.yml` (PR BeeHache/harborline-infrastructure#9).
  - **Status:** Verified via `scripts/test-incident-alerting.sh` validating promtool/amtool configs, unit tests, and parallel multi-recipient SMS fan-out recorded in `harborline-sms-mock:8095` WireMock journal.
- [x] **Audit Trail Storage** *(Completed)*
  - **Description:** Security event logs retained for a minimum of 90 days for forensic readiness and compliance.
  - **Action:**
    - Configured Grafana Loki storage engine with `compactor` enabled (`retention_enabled: true`, `delete_request_store: filesystem`) and 90-day retention ceiling (`limits_config.retention_period: 2160h`) in `harborline-infrastructure/local-infrastructure/configs/loki-config.yaml` (PR BeeHache/harborline-infrastructure#11).
    - Enriched Vector log ingestion pipeline (`local-infrastructure/configs/vector.yaml`) with security audit tagging (`.audit_retention = "90d"`) and indexed label forwarding to Loki.
    - Authored host-level Docker daemon logrotate policy (`harborline-infrastructure/monitoring/logrotate/harborline-audit.conf`) enforcing daily rotation and 90 preserved compressed archives (`rotate 90`, `daily`, `compress`, `copytruncate`).
    - Published Master Audit Trail Storage & Retention Strategy (`harborline-infrastructure/monitoring/audit_trail_strategy.md`) establishing forensic event taxonomy, log immutability, and zero-knowledge privacy rules.
    - Authored automated verification test suite `scripts/test-audit-trail-retention.sh` validating Loki retention parameters, compactor state, Vector tags, and host logrotate directives.
  - **Status:** Verified via `scripts/test-audit-trail-retention.sh` and integrated into `scripts/smoke-test-phase0.sh` (PR BeeHache/harborline-infrastructure#11).

---

## 6. Launch-Day Production Verification (Phase 0)

> [!NOTE]
> Complete these operational checks when promoting Phase 0 to live production via [production_cloud_provisioning_runbook.md](./production_cloud_provisioning_runbook.md).

- [ ] **Deploy Cloudflare Podcast Edge Worker to Production**
  - Run `wrangler deploy --env production` in `harborline-infrastructure/cloudflare/podcast-stream-worker/` so production receives the latest stream prefetch, manifest error handling, edge RSS/Atom caching (`/podcasts/shows/*`), and telemetry dedupe/timeout (`harborline-infrastructure#59`).
  - Confirm `EDGE_WORKER_HMAC_SECRET` matches `harborline-podcasts` and verify both `/podcasts/stream/*` and `/podcasts/shows/*` routes are active on `podcasts.harborline.social` and `api.harborline.social`.
- [ ] **Rotate Managed PostgreSQL `doadmin` Password**
  - Rotate the DigitalOcean Managed PostgreSQL `doadmin` credential (previously logged in plaintext by `postgres-exporter` before `harborline-infrastructure#57`) and confirm `postgres-exporter` scrapes cleanly without `--auto-discover-databases`.
- [ ] **Production Secrets, Keys & Edge TLS**
  - Confirm production uses a freshly generated 4096-bit RSA JWT keypair (`generate-prod-keys.sh`), live OAuth/Twilio/Spaces/Stripe credentials, and Cloudflare `Full (Strict)` SSL. Verify zero mock services or dev keys exist in production.
- [ ] **Live Production Smoke Verification**
  - Verify `https://api.harborline.social/health`, `https://publisher.harborline.social`, and a public podcast RSS/Atom feed on `https://podcasts.harborline.social`.
  - Confirm RSS enclosure URLs point to `https://podcasts.harborline.social/podcasts/stream/...` and repeated feed polls return `X-Harborline-Feed-Cache: HIT`.
  - Confirm `harborline-podcasts` runs with `open-in-view: false` and `JOIN FETCH e.show` (`harborline-podcasts#24`, `harborline-podcasts#25`) with zero `LazyInitializationException` or `HikariPool` errors.
- [ ] **Observability & Alerting Confirmation**
  - Confirm all Droplet B Prometheus scrape targets report `UP` and Alertmanager Slack/Twilio test routing delivers as expected.

### Staging Harness Follow-Ups (Non-Blocking for Production)
- Replace Let's Encrypt on ephemeral `mock-oauth2-staging.harborline.social` with a Cloudflare Origin CA cert or persisted Caddy `/data` cert to avoid Let's Encrypt's 5-cert/168h rate limit.
- Update the Tailscale Admin Console SSH ACL for `harborline-admin-staging-node` / `root` from `"check"` to `"accept"` so `run-staging-load-test.sh` can export Prometheus `query_range` metrics non-interactively.
- Optionally size up or instrument the `k6` generator VM and vary listener IPs/User-Agents to benchmark past ~345 Mbps and model multi-listener telemetry volume.


