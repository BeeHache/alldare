# Staging Deployment Checklist (Dual-Droplet Ephemeral Cloud)

This operational checklist defines the required verification steps, configuration requirements, and execution procedures to deploy and validate the Harborline Platform in the **DigitalOcean Ephemeral Staging Environment**.

The staging environment implements the **Snapshot & Destroy** pattern documented in [`ephemeral_staging_runbook.md`](ephemeral_staging_runbook.md). It supports independent or joint provisioning of:
- **Droplet A (Core Platform: `harborline-staging`)**: Edge OpenResty Gateway, Public BFF (`harborline-api`), Auth, Media Library, Podcasts Syndication, Financial/Billing, and backing datastores.
- **Droplet B (Staff Enclave: `harborline-admin-staging`)**: Air-gapped back-office node with **0 open public ports**, Staff Admin Gateway, Unleash Feature Flag control plane, Dozzle log streamer, and Staff BFF (`harborline-admin-api`) accessible strictly over Tailscale WireGuard.

```mermaid
flowchart LR
    A["1. Credentials & Auth"] --> B["2. Shared Cloud Resources"]
    B --> C["3. Snapshot Selection"]
    C --> D["4. On-Demand Spin-Up"]
    D --> E["5. Remote Automated Tests"]
    E --> F["6. Teardown & Cost Halting"]
```

---

## 1. Credentials & Operator Tooling Pre-Flight

Ensure the following tools and secrets are present in your local execution environment (or configured in `.env.cloud` / `.env` in the repository root):

- [x] **DigitalOcean CLI (`doctl`) Authenticated & Verified**:
  - `doctl` version `v2.3.0-release` installed at `/usr/local/bin/doctl`.
  - Authenticated as `benvking@gmail.com` (`Status: active`, `Team: My Team`, `Droplet Limit: 10`).
  - Account verified via `doctl account get`.
  - Snapshot querying verified using `doctl compute snapshot list --resource droplet`.
- [x] **Cloudflare API Configuration & Zone Verified**:
  - `CLOUDFLARE_API_TOKEN` and `CLOUDFLARE_ZONE_ID` (`366f3a2e14ee04e42dd75043f9db70ab`) active in `.env.cloud`.
  - Token verified against Cloudflare API (`Token Status: active`, Zone: `harborline.social`, Plan: Free Website).
  - SSL/TLS mode confirmed active (`Full (Strict)` required for production).
  - Automated DNS record updates verified for:
    - `staging.harborline.social` (Apex web landing & Publisher SPA)
    - `api-staging.harborline.social` (OpenResty Gateway & BFF)
    - `podcasts-staging.harborline.social` (RSS 2.0 / Atom 1.0 Feeds)
    - `media-staging.harborline.social` (Media upload ingress & CDN alias)
    - `cdn-staging.harborline.social` (DO Spaces CDN edge delivery)
- [x] **Tailscale Auth Key Configured**:
  - `TS_AUTHKEY` populated in `.env.cloud` (`tskey-auth-...`).
  - Verified automated injection into `droplet-b-admin` container mesh during `staging.sh up`.
  - Operator device connected to Tailscale mesh to access `http://harborline-admin-staging-node`.
- [x] **Local Operator Tooling**:
  - `jq`, `curl`, `ssh`, and `node` (v20+) / `npm` verified on operator workstation.

---

## 2. Standing Shared Cloud Infrastructure

Verify that shared backing cloud resources are provisioned and accessible:

- [x] **Managed PostgreSQL 16 Staging Databases Provisioned (Option 1 — $0 Extra Cost)**:
  - Cluster `harborline-postgres-prod` (`5cbe7c95-d2de-49dc-aa05-373c30114e5d`) online in `nyc3` (`PostgreSQL 16`).
  - Private VPC network `default-nyc3` (`084158e5-a1e0-44d9-bfd3-0c7af56cfc23`, `10.108.0.0/20`) confirmed active.
  - **10/10 logical staging databases provisioned on cluster**:
    - `harborline_auth_staging` (Auth microservice)
    - `harborline_profiles_staging` (User profiles & social graph)
    - `harborline_podcasts_staging` (Podcast RSS/Atom syndication & episodes)
    - `harborline_media_staging` (Media Library & asset storage tracking)
    - `harborline_financial_staging` (Stripe subscription tiers & billing)
    - `harborline_posts_staging` (Posts & updates engine)
    - `harborline_feeds_staging` (Fan-out timelines)
    - `harborline_comments_staging` (Contextual interaction threads)
    - `harborline_admin_staging` (Staff operations & audit log trail)
    - `unleash_staging` (Unleash feature flag control plane)
  - Fully automated in `scripts/staging.sh` (`ensure_staging_databases` executed on `up`, `setup`, or standalone via `./scripts/staging.sh databases`).
- [x] **DigitalOcean Spaces S3 Bucket & CDN Provisioned**:
  - Dedicated staging media bucket `harborline-media-staging` created in `nyc3`.
  - Security & lifecycle policies applied via [`scripts/manage-spaces.py`](../../scripts/manage-spaces.py):
    - Bucket Policy: Default private root with public read under `/public/*`.
    - Lifecycle Configuration: Automated 24h purge for `temp/` uploads and 7-day abort for incomplete multipart uploads.
    - CORS Configuration: Cross-origin access enabled for `https://harborline.social`, `https://*.harborline.social`, and local development origins.
  - DO Spaces CDN endpoint `harborline-media-staging.nyc3.cdn.digitaloceanspaces.com` provisioned (`ID: ccdc7b2e-0e45-469e-88a9-b7b4641949c2`).
  - Cloudflare CNAME routing verified:
    - `cdn-staging.harborline.social` $\rightarrow$ `harborline-media-staging.nyc3.cdn.digitaloceanspaces.com` (Proxied ☁️)
    - `media-staging.harborline.social` $\rightarrow$ `cdn-staging.harborline.social` (Proxied ☁️)
  - S3 credentials populated in `.env.cloud` (`DO_SPACES_KEY`, `DO_SPACES_SECRET`, `DO_SPACES_BUCKET`, `DO_SPACES_REGION`, `DO_SPACES_ENDPOINT`, `DO_SPACES_CDN_ENDPOINT`).
  - Fully automated in `scripts/staging.sh` (`ensure_staging_spaces` executed on `up`, `setup`, or standalone via `./scripts/staging.sh spaces`).
- [x] **Stripe Test Mode Configuration**:
  - Stripe Sandbox credentials populated and verified in GitHub repository secrets (`BeeHache/harborline`):
    - `STRIPE_SECRET_KEY` (`sk_test_...`) active in repository secrets.
    - `STRIPE_WEBHOOK_SECRET` (`whsec_...`) active in repository secrets.
  - Stripe Webhook destination configured in Stripe Dashboard:
    - Endpoint URL: `https://api-staging.harborline.social/api/v1/billing/webhook`
    - Events: `checkout.session.completed`, `customer.subscription.*`, `invoice.payment_*`
  - Automatically injected into staging compose mesh during CD deploy (`.github/workflows/deploy-staging.yml`) or via local `.env.cloud`.

---

## 3. Golden Snapshot Inventory & Initial Setup

Before launching on-demand staging nodes, inspect golden snapshot availability in DigitalOcean:

- [x] **Status & Inventory Query (`./scripts/staging.sh status`)**:
  - Verified live: No active staging droplets found (compute billing halted at `$0.00/hr`).
  - Snapshot inventory check: No snapshots currently exist matching `harborline-staging-golden-*` or `harborline-admin-staging-golden-*`.
- [ ] **Initial Golden Snapshot Provisioning (One-Time Prerequisite)**:
  - Because no snapshots exist in the DigitalOcean account yet, run the initial automated setup before `up`:
    ```bash
    # Provision base droplet, cache platform images/repos, capture snapshot 'v1', and destroy base droplet:
    ./scripts/staging.sh setup --all
    # Or individually:
    ./scripts/staging.sh setup --droplet core
    ./scripts/staging.sh setup --droplet admin
    ```
  - This captures:
    - Droplet A: `harborline-staging-golden-v1` (~10 GB, ~$0.60/mo)
    - Droplet B: `harborline-admin-staging-golden-v1` (~6 GB, ~$0.36/mo)

---

## 4. Spin-Up Execution (`scripts/staging.sh up`)

Choose the target scope matching your testing objectives:

### Option A: Public Platform Only (Droplet A)
- [ ] Execute:
  ```bash
  ./scripts/staging.sh up --droplet core
  ```
  - Provisions `harborline-staging` (`s-4vcpu-8gb`) attached to `harborline-vpc-nyc3`.
  - Updates Cloudflare DNS A records pointing to the newly assigned public IP.
  - Pulls latest `master` trunk and launches `droplet-a-core` Docker Compose stack.
  - Polling loop verifies `https://staging.harborline.social/health` reports `200 OK`.

### Option B: Staff Admin Enclave Only (Droplet B)
- [ ] Execute:
  ```bash
  ./scripts/staging.sh up --droplet admin
  ```
  - Provisions `harborline-admin-staging` (`s-2vcpu-4gb`) attached to `harborline-vpc-nyc3`.
  - Enforces **0 open public ports** (firewall blocks all direct internet ingress).
  - Joins Tailscale WireGuard mesh using `TS_AUTHKEY`.
  - Launches `droplet-b-admin` Docker Compose stack linked to `DROPLET_A_VPC_IP`.

### Option C: Coordinated Dual-Droplet Cluster (Both)
- [ ] Execute:
  ```bash
  ./scripts/staging.sh up --all
  ```
  - Provisions Droplet A first, updates DNS, and queries its private VPC IP (`10.x.x.x`).
  - Provisions Droplet B, passing `DROPLET_A_VPC_IP` into its environment.
  - Verifies health across both public edge and internal Tailscale endpoints.

---

## 5. Verification & Automated Remote Functional Testing

Execute the remote functional test suite in [`tests/staging`](../../tests/staging) using [`scripts/staging.sh test`](../../scripts/staging.sh) or [`scripts/run-staging-tests.sh`](../../scripts/run-staging-tests.sh):

```bash
# Test Core Public Platform only (Suites 01-07: 27 tests)
./scripts/staging.sh test --droplet core

# Test Staff Admin Enclave only (Suite 08 over Tailscale)
./scripts/staging.sh test --droplet admin

# Test Full Platform (12 Suites: 51 tests; Suite 08 & 10 conditionally skipped if targets omitted)
./scripts/staging.sh test --droplet both
```

### Verification Criteria (45 Assertions across 11 Suites)
- [x] **Suite 01: Health & Edge Routing** *(3/3 passed)*
  - Gateway ping (`GET /health`) returns `200 OK` with `X-Request-ID`.
  - Auth JWKS discovery (`GET /oauth2/jwks`) returns active RSA public keys.
  - Spring Boot BFF Actuator (`GET /actuator/health`) returns `UP` status.
- [x] **Suite 02: Multi-Tenant Isolation** *(6/6 passed)*
  - Creator A successfully creates podcast show and draft episode.
  - Creator B receives `403 Forbidden` attempting to update, publish, or delete Creator A's draft episode.
  - Creator B receives `403 Forbidden` attempting to delete Creator A's show.
- [x] **Suite 03: Subscription & Billing Lifecycle** *(3/3 passed)*
  - Stripe Checkout Session creation returns signed checkout URL.
  - Stripe Customer Portal returns valid billing session URL.
  - Simulated `checkout.session.completed` webhook triggers entitlement promotion to `CREATOR_PRO`.
- [x] **Suite 04: Podcasts Syndication & Streaming Proxy** *(3/3 passed)*
  - Public RSS 2.0 XML feed validates with Apple Podcasts iTunes XML extensions.
  - Public Atom 1.0 XML syndication feed validates.
  - Strategy B live chunked MP3 streaming proxy responds with `Accept-Ranges: bytes`.
- [x] **Suite 05: Media Library & Asset Storage** *(4/4 passed)*
  - Presigned S3 upload URL generation for asset ingestion.
  - Creator Media Library listing and asset filtering.
  - Storage path tenant isolation (Creator B blocked from mutating Creator A assets).
- [x] **Suite 06: Analytics & ClickHouse Telemetry** *(4/4 passed)*
  - Platform summary analytics retrieval.
  - Trending hashtag aggregations and creator leaderboards.
  - Unauthenticated access blocks on protected metrics.
- [x] **Suite 07: Web UI & SPA Shell Delivery** *(4/4 passed)*
  - Apex landing page HTML rendering and branding.
  - Defense-in-depth HTTP security headers (`DENY`, `nosniff`, `Permissions-Policy`).
  - Publisher Angular SPA shell delivery.
  - End-to-end distributed tracing propagation (`X-Request-ID`).
- [ ] **Suite 08: Staff Admin & Feature Flags** *(Over Tailscale Mesh — skipped when executed outside Droplet B private network)*
  - Staff Admin Gateway health check (`GET /health`).
  - Unleash Feature Flag control plane access control (`GET /flags/`).
  - Staff Admin API audit log inspection (`GET /api/v1/admin/audit-logs`).
  - Fleet system status probe (`GET /api/v1/admin/system/status`).
- [ ] **Suite 09: Core Social Graph, Timeline Fan-Out & Comments** *(6 tests)*
- [ ] **Suite 10: Full-Mesh Prometheus Observability & DigitalOcean Metrics Agent** *(3 tests; skipped when Droplet A SSH target is omitted)*
- [ ] **Suite 11: Podcast DAI Edge Stitching & Telemetry** *(5 tests)*

> [!NOTE]
> The historical run executed against `api-staging.harborline.social` on 2026-11-10 predated Suites 09–11: **27 passed / 27 executed (100% pass rate)**, 4 skipped (Suite 08 air-gapped Tailscale node).

---

## 6. Teardown & Cost Halting (`scripts/staging.sh down`)

Once testing is complete, destroy active Droplets to eliminate running compute charges:

- [ ] **Teardown Command**:
  ```bash
  # Destroy target node(s) and halt compute billing immediately:
  ./scripts/staging.sh down --droplet core
  ./scripts/staging.sh down --droplet admin
  ./scripts/staging.sh down --all
  ```
  - Destroys active Droplet(s) to halt compute billing immediately ($0.00/hr).
  - Explicitly reports persistent status of retained Managed PostgreSQL logical databases and Spaces S3 object storage ($0.00 incremental compute cost).
- [ ] **Capture Updated Golden Snapshot** *(Recommended if software or dependencies were updated)*:
  ```bash
  ./scripts/staging.sh down --all --save-snapshot --prune 2 --yes
  ```
  - Automatically powers down nodes cleanly before capturing snapshots.
  - Tags snapshot with current timestamp (`harborline-staging-golden-YYYYMMDD-HHMMSS`).
  - Prunes obsolete snapshots to retain only the 2 most recent versions.
  - Destroys active Droplets immediately, reducing ongoing cost to ~$0.60–$1.20/month for snapshot storage.

---

## Related References
- Ephemeral Staging Runbook: [`ephemeral_staging_runbook.md`](ephemeral_staging_runbook.md)
- Operational Verification Runbook: [`operational_verification_runbook.md`](operational_verification_runbook.md)
- Production Provisioning Runbook: [`production_cloud_provisioning_runbook.md`](production_cloud_provisioning_runbook.md)
- Master Infrastructure Plan: [`master_infrastructure_plan.md`](../infrastructure/master_infrastructure_plan.md)
- Admin Droplet Architecture: [`admin_droplet_infrastructure_design.md`](../infrastructure/admin_droplet_infrastructure_design.md)
