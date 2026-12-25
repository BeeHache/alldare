# Harborline Platform — Operational Toolchain (`scripts/`)

This directory houses the operational, lifecycle, testing, and multi-repository scripts supporting the decentralized Harborline Platform.

> [!TIP]
> The recommended entry point for executing these scripts is the root **Unified Platform CLI** (`./harborline`). Direct execution of scripts within `scripts/` and their respective subdirectories is also fully supported.

---

## 1. Directory Structure & Taxonomy

The operational toolchain is organized into domain-specific subdirectories:

```text
scripts/
├── cloud/           # Cloud infrastructure, DNS, provisioning & deployment
├── local/           # Local emulation, simulated cloud & Docker Compose stacks
├── testing/         # End-to-end smoke tests, staging validation & security audits
├── mobile/          # Android emulator, KMP APK compilation & debugging
├── workspace/       # Multi-repository git operations, hooks & version management
└── utils/           # Test fixtures, media generators & event simulation
```

> [!NOTE]
> Relative symlinks are maintained in `scripts/` pointing to the categorized subdirectories to preserve 100% backwards compatibility with legacy runbooks, CI/CD runners, and remote droplet deployment scripts.

---

## 2. Directory Reference

### ☁️ Cloud & Production (`scripts/cloud/`)
Operational CLI scripts managing external cloud infrastructure, DNS, object storage, and compute nodes:
* **`production.sh`**: Production Cloud Lifecycle Manager. Orchestrates provisioning (Phases 1–5: VPC, DB, S3, Droplets, Cloudflare, UFW), zero-downtime rolling updates, single-service rollbacks, database cluster backups, and status dashboards.
* **`staging.sh`**: Ephemeral Staging Lifecycle Manager. Spins up/down Droplets from golden snapshots, synchronizes DNS, verifies Managed Postgres, and halts compute billing when idle.
* **`staging-reaper.sh`**: Automated TTL Reaper. Scheduled cron job detecting and tearing down orphaned staging Droplets exceeding maximum age thresholds.
* **`cloudflare.sh`**: Cloudflare DNS & Edge Automation CLI. Manages DNS records (A, CNAME), SSL/TLS strict mode, and edge cache purging.
* **`sync-cloudflare-ufw.sh`**: Firewall Synchronizer. Fetches official Cloudflare edge IP ranges and configures host UFW firewalls to drop direct IP traffic.
* **`run-staging-load-test.sh`**: Ephemeral k6 Load Testing Orchestrator. Provisions an ephemeral generator droplet in DigitalOcean `nyc3` (`harborline-vpc-nyc3`), executes multi-stage k6 scenarios against the staging gateway, extracts performance reports, and auto-destroys the generator node.
* **`manage-spaces.py`**: DigitalOcean Spaces Manager. Idempotently provisions S3 buckets, CORS policies, file expiration lifecycles, and CDN origins.

### 💻 Local Development (`scripts/local/`)
Scripts managing local containerized development environments and simulated cloud services:
* **`start-local-infrastructure.sh` / `stop-local-infrastructure.sh`**: Launches the simulated cloud layer (PostgreSQL 16, MinIO S3, Valkey 8.0, Spaces CDN simulator, DNS, WireMock SMS mock, Alertmanager, Prometheus).
* **`start-droplet-b.sh` / `stop-droplet-b.sh`**: Launches the isolated Droplet B staff admin enclave (Unleash feature flags, Admin UI, Admin BFF API).
* **`start-phase0-local.sh` / `start-phase0.sh`**: Boots the Phase 0 podcast creator studio and RSS syndication Docker Compose stack.
* **`start-droplet-phase0.sh` / `stop-droplet-phase0.sh`**: Manages the Phase 0 droplet container stack.
* **`build-local-phase0.sh`**: Compiles and packages local Docker images for the Phase 0 microservices and Angular web apps.

### 🧪 Testing & Security Audits (`scripts/testing/`)
Automated verification, compliance testing, and security scanning suites:
* **`smoke-test-phase0.sh`**: Master 34-step Phase 0 automated smoke test suite verifying end-to-end health, database schemas, media uploads, and RSS feeds.
* **`test-e2e.sh` / `test-playwright.sh`**: Playwright browser automation test runner executing headless Chromium and WebKit tests against local or staging environments.
* **`test-load.sh`**: k6 load and capacity testing runner executing against staging droplets via `scripts/cloud/run-staging-load-test.sh`.
* **`run-staging-tests.sh`**: Automated staging verification suite (11 suites / 45 tests) executing Vitest integration tests against remote staging gateways.
* **`security-scan-phase0.sh`**: Container and dependency vulnerability scanner leveraging OWASP ZAP and static container audits.
* **`verify-route-parity.sh`**: Route Contract Parity Validator. Asserts 1:1 route path parity between backend `ApiRoutes.java` and frontend `api-routes.ts`.
* **Targeted Security & Hardening Tests (`test-*.sh` / `test-*.py`)**:
  * `test-cors-csp.sh`: Validates Cross-Origin Resource Sharing and Content Security Policies.
  * `test-gateway-secret.sh`: Verifies edge-to-service shared secret authorization.
  * `test-spoof-detection.sh`: Tests reverse-proxy spoofing and client IP verification defenses.
  * `test-rate-limits.sh` / `test-rate-limits.py`: Tests rate limiting and burst throttling at the gateway.
  * `test-jwks-rotation.sh`: Validates dynamic JSON Web Key Set rotation and signature verification.
  * `test-rsa-keys.sh`: Asserts RSA key isolation and permissions.
  * `test-db-valkey-hardening.sh`: Verifies database connection limits, SSL enforcement, and Valkey authentication.
  * `test-audit-trail-retention.sh`: Verifies admin audit log retention and immutable event stream behavior.
  * `test-phone-otp-limits.sh`: Verifies SMS OTP rate limits and toll-fraud prevention controls.
  * `test-incident-alerting.sh`: Tests Prometheus and Alertmanager notification dispatch.
  * `test-rollback-and-restore.sh`: Verifies database backup and point-in-time table restoration.
  * `test-s3-storage-security.sh`: Tests object storage bucket ACLs and presigned URL access restrictions.
  * `test-dependency-audit.sh`: Scans workspace dependencies for known CVEs.
  * `test-cve-2026-91403.sh`: Regression verification test for HTTP request splitting.
  * `test-java4shell.sh` / `test-cve-2026-114938.sh`: Validates CPU AVX-512 VBMI vulnerability surface, verifies `-XX:UseAVX=2` mitigation across all 12 Compose manifests, and audits active container runtimes.
  * `test-phase-a-wiring.sh`: Audits Phase A pre-launch production wiring across parent cloud scripts, OpenResty `:9100` VPC metrics proxy, persistent Chronicle outbox volumes, Droplet B gRPC/DB pool configs, Phase 0 Kvrocks/Valkey isolation, and Vector/Dozzle observability.
  * `test-phase-b-hardening.sh`: Audits Phase B security, reliability, and throughput hardening across PgBouncer (`:25061` + `prepareThreshold=0` + direct `:25060` Flyway), global `x-gateway-secret` gRPC interceptors, Tailscale WireGuard east-west bindings, stream consumer adaptive backoff/DLQ, `SmartLifecycle` outbox drain + Tier-0 reconciliation, and FFmpeg worker guardrails.

### 📱 Mobile Development (`scripts/mobile/`)
Android Virtual Device (AVD) and Kotlin Multiplatform build helpers:
* **`start-emulator.sh`**: Auto-detects Android SDK installation, selects an available AVD, and boots the native emulator with GPU acceleration.
* **`build-apk.sh`**: Compiles the KMP project and builds the debug Android application APK (`androidApp-debug.apk`).
* **`deploy-apk.sh`**: Locates running ADB devices/emulators, installs the APK, and launches `social.harborline.mobile`.
* **`tail-logcat.sh`**: Tails and formats Android system logcat output filtered for the platform package ID.

### 📦 Workspace & Multi-Repo (`scripts/workspace/`)
Coordination tools for managing the 29 decoupled platform repositories:
* **`repos.sh`**: Single source of truth defining the list of platform repositories and GitHub organization.
* **`checkout-and-pull-master.sh`**: Iterates across all sub-repositories, checks out `master`, and fast-forward pulls the latest changes.
* **`run-in-each.sh`**: Runs an arbitrary shell command across all child repositories (with `--fail-fast` and `--exclude` options).
* **`install-git-hooks.sh`**: Installs the pre-push git hook (`.githooks/pre-push`) across all 29 repositories to block accidental direct pushes to `master`.
* **`set-platform-version.sh`**: Inspects or bumps the central Maven platform release version (`${revision}`) across parent POMs.
* **`push-all-repos.sh`**: Pushes commits across all sub-repositories to origin.
* **`rebuild-ghcr-images.sh`**: Triggers GitHub Actions `workflow_dispatch` on `master` across all 14 Java microservices (+ `media-worker`) and Angular SPAs to publish fresh `:latest` GHCR images.
* **`commit-all-modified.sh` / `commit-all-staged.sh`**: Batch commits modified or staged files across repositories.

### 🛠️ Utilities & Fixtures (`scripts/utils/`)
* **`generate-test-media.py`**: Generates synthetic test media files (MP3 audio, MP4 video, JPG/PNG images) for upload and streaming tests.
* **`send-internal-like.sh`**: Injects test interaction events into internal microservice event queues.

---

## 3. Usage & CLI Dispatcher

### Preferred: Unified CLI (`./harborline`)
```bash
# View command help
./harborline --help

# Start local infrastructure
./harborline local infra start

# Run automated smoke suite
./harborline test smoke

# Run route contract parity check
./harborline test parity

# Pull master across all 29 repos
./harborline repo pull
```

### Direct Script Execution
Scripts may also be executed directly:
```bash
# Direct category path
./scripts/cloud/staging.sh status
./scripts/testing/smoke-test-phase0.sh

# Via compatibility symlink
./scripts/staging.sh status
./scripts/smoke-test-phase0.sh
```

---

## 4. Prerequisites & Environment

* **Operating System**: Linux or macOS.
* **Dependencies**: Bash 4.x+, Docker Compose v2, curl, jq, Python 3.10+.
* **Environment Credentials**: Operational scripts look for `.env.cloud` or `.env` in the repository root for credentials:
  * `DIGITALOCEAN_TOKEN` — DigitalOcean API token.
  * `CLOUDFLARE_API_TOKEN` — Cloudflare API token.
  * `DO_SPACES_KEY` & `DO_SPACES_SECRET` — DigitalOcean Spaces S3 credentials.

---

## 5. Quality Gate

All scripts in this directory are validated via GitHub Actions in [.github/workflows/scripts-ci.yml](../.github/workflows/scripts-ci.yml):
1. **Syntax Validation**: `find scripts/ -type f -name "*.sh" -exec bash -n {} +`
2. **ShellCheck**: Static analysis across operational cloud scripts.
3. **Dry-Run Validation**: Verification of `--help` and `--dry-run` execution across all operational CLIs.
