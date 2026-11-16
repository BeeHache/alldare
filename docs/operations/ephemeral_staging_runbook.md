# Ephemeral Dual-Droplet Staging Environment Runbook (Snapshot & Destroy)

This runbook defines the operational procedures for managing Alldare's on-demand staging environment using the **Ephemeral On-Demand Staging Strategy (Snapshot & Destroy)**.

To maintain 100% production parity without incurring 24/7 compute costs ($48–$72/mo) for idle staging nodes, the platform operates staging on-demand:
- **Cost Efficiency:** DigitalOcean charges the full hourly rate for powered-off Droplets ($48/mo for Core, $24/mo for Admin), but charges only **$0.06/GB/month** for disk snapshots (~$0.60–$1.20/mo). Destroying staging Droplets between testing sprints reduces non-production compute expenses by **~98%**.
- **Dual-Droplet Parity:** Supports independent or concurrent lifecycle management of **Droplet A** (Core Public Edge, Gateway, BFF, Media, Podcasts) and **Droplet B** (Air-Gapped Staff Operations, Unleash Feature Flags, Tailscale WireGuard mesh).
- **Speed to Test:** Spinning up Droplets directly from golden snapshots takes **< 2 minutes** with all Docker images, configs, and dependencies ready to execute.

```mermaid
flowchart TD
    subgraph IdleState ["Idle / Inactive State (~$0.60–$1.20/mo)"]
        SNAP_A["Droplet A Snapshot<br/>(alldare-staging-golden-vX)"]
        SNAP_B["Droplet B Snapshot<br/>(alldare-admin-staging-golden-vX)"]
    end

    subgraph ActiveSprint ["Active Pre-Release Testing (~$0.107/hr total)"]
        SNAP_A -->|1. Boot Core| BOOT_A["Droplet A: Core Platform<br/>(s-4vcpu-8gb, alldare-vpc-nyc3)"]
        SNAP_B -->|2. Boot Admin| BOOT_B["Droplet B: Staff Enclave<br/>(s-2vcpu-4gb, Zero Public Ports)"]
        BOOT_A <-->|VPC Link 10.x.x.x| BOOT_B
        BOOT_B <-->|Tailscale Mesh| STAFF["Staff Operations<br/>Unleash, Dozzle, Audit Logs"]
        BOOT_A -->|3. Run Test Suite| RUN["./scripts/staging.sh test --droplet both<br/>(8 Suites, 31 Tests)"]
        RUN -->|4. Test Results Validated| VERIF["✅ Staging Passes All 31 Checks"]
    end

    subgraph TeardownState ["Teardown & Cost Elimination"]
        VERIF -->|5. Save Snapshots| NEWSNAP["Capture Updated Snapshots<br/>(alldare-staging-golden-... / admin-golden-...)"]
        NEWSNAP -->|6. Destroy Droplets| DESTROY["Destroy Staging Droplets<br/>(Compute Billing Halts Immediately)"]
        DESTROY --> IdleState
    end
```

---

## Ephemeral Staging Lifecycle CLI (`scripts/staging.sh`)

The platform provides a unified CLI helper script, [`scripts/staging.sh`](file:///home/ben/Projects/alldare/scripts/staging.sh), which automates all procedures in this runbook:

```bash
# Display active status, IPs, DNS, and snapshots for both Core and Admin droplets
./scripts/staging.sh status

# Spin up Droplet A (Core Public Platform) only
./scripts/staging.sh up --droplet core

# Spin up Droplet A with Phase 0 stack (Publisher Studio & RSS syndication only)
./scripts/staging.sh up --droplet core --stack phase0

# Spin up Droplet B (Air-Gapped Staff Admin Enclave) only
./scripts/staging.sh up --droplet admin

# Spin up both Droplets linked via VPC (alldare-vpc-nyc3)
./scripts/staging.sh up --all

# Run automated functional test suite against active staging environment
./scripts/staging.sh test --droplet both

# Destroy both staging nodes to halt compute billing (capturing snapshots and pruning older ones)
./scripts/staging.sh down --all --save-snapshot --prune 2 --yes

# Preview any action without modifying cloud resources
./scripts/staging.sh up --all --dry-run
```

---

## 1. Initial Staging Setup & Golden Snapshot Creation (One-Time)

### Automated Setup
```bash
# Capture initial golden snapshots for Core, Admin, or Both
./scripts/staging.sh setup --droplet core
./scripts/staging.sh setup --droplet admin
./scripts/staging.sh setup --all
```

### Manual Execution Procedures
1. **Provision Staging Node:**
   - **Droplet A:** Create Droplet `alldare-staging` (`s-4vcpu-8gb`) in `nyc3` attached to `alldare-vpc-nyc3`.
   - **Droplet B:** Create Droplet `alldare-admin-staging` (`s-2vcpu-4gb`) in `nyc3` attached to `alldare-vpc-nyc3` with **0 open public ports** (Tailscale WireGuard only).
2. **Pre-Cache Docker Images & Dependencies:**
   - Clone platform repositories and build/pull all service containers.
   - Run [`scripts/run-staging-tests.sh`](file:///home/ben/Projects/alldare/scripts/run-staging-tests.sh) to confirm 100% test pass rate.
3. **Capture Initial Golden Snapshot:**
   - Power off the Droplet: `poweroff`.
   - In DigitalOcean Console $\rightarrow$ **Images** $\rightarrow$ **Snapshots** (or via `doctl compute droplet-action snapshot <ID> --snapshot-name <prefix>v1`).
   - Destroy the setup Droplet to eliminate compute costs immediately.

---

## 2. On-Demand Spin-Up from Snapshot (When Testing is Needed)

When a release or infrastructure change requires pre-production staging verification:

### Automated Spin-Up
```bash
# Target Core, Admin, or Both
./scripts/staging.sh up --droplet core
./scripts/staging.sh up --droplet admin
./scripts/staging.sh up --all
```

### Cloudflare DNS Configuration
When Droplet A boots, [`scripts/staging.sh`](file:///home/ben/Projects/alldare/scripts/staging.sh) automatically points Cloudflare DNS `A` records to the new Core Droplet public IP:
- `staging.alldare.online` $\rightarrow$ Web Landing & Angular SPA Shell
- `api-staging.alldare.online` $\rightarrow$ OpenResty Gateway & BFF
- `podcasts-staging.alldare.online` $\rightarrow$ RSS 2.0 / Atom 1.0 Syndication Feeds
- `media-staging.alldare.online` $\rightarrow$ Asset Upload Presigned Ingress
- `cdn-staging.alldare.online` $\rightarrow$ Static Media Delivery

### Staff Admin Access (Droplet B)
Droplet B maintains **Zero Open Public Ports**. Access is restricted strictly to authorized staff over the **Tailscale WireGuard Mesh** on standard Port 80:
- `http://alldare-admin-staging-node/` $\rightarrow$ Staff Angular SPA
- `http://alldare-admin-staging-node/api/v1/admin/` $\rightarrow$ Staff Admin API & BFF
- `http://alldare-admin-staging-node/flags/` $\rightarrow$ Unleash Feature Flag Control Plane
- `http://alldare-admin-staging-node/logs/` $\rightarrow$ Dozzle Real-Time Container Streamer

---

## 3. Automated Functional & Multi-Tenant Test Suite

The staging test suite located in [`tests/staging`](file:///home/ben/Projects/alldare/tests/staging) validates 8 functional suites covering 31 end-to-end assertions:

```bash
# Run against staging API gateway
./scripts/run-staging-tests.sh --url https://api-staging.alldare.online

# Run against both public API and Tailscale Admin gateway
./scripts/run-staging-tests.sh --url https://api-staging.alldare.online --admin-url http://alldare-admin-staging-node

# Run targeted suite (e.g., isolation or admin staff)
./scripts/run-staging-tests.sh isolation
./scripts/run-staging-tests.sh --admin-url http://alldare-admin-staging-node 08_admin_staff
```

### Test Suite Inventory
1. **`01_health.test.ts`**: Gateway ping (`/health`), RSA JWKS discovery (`/oauth2/jwks`), Spring Boot Actuator status (`/actuator/health`).
2. **`02_isolation.test.ts`**: Multi-tenant isolation ensuring Tenant B cannot mutate, publish, or delete Tenant A's draft episodes or shows (enforcing 403 Forbidden).
3. **`03_subscription.test.ts`**: Stripe Checkout session creation, Customer Portal links, and webhook-driven `checkout.session.completed` tier promotion.
4. **`04_podcasts_syndication.test.ts`**: Open RSS 2.0 XML with iTunes tags, Atom 1.0 XML feeds, and live chunked audio proxy streaming with `Accept-Ranges: bytes`.
5. **`05_media_storage.test.ts`**: Presigned S3 upload URLs, Media Library queries, and storage path tenant isolation.
6. **`06_analytics_telemetry.test.ts`**: Summary platform analytics, trending hashtags and creator leaderboards, unauthenticated protection.
7. **`07_web_ui.test.ts`**: Web landing page, Publisher SPA shell, HTTP security headers (`DENY`, `nosniff`), and distributed tracing (`X-Request-ID`).
8. **`08_admin_staff.test.ts`**: Droplet B Staff Admin Gateway health, Unleash Feature Flag control plane access control, and staff audit log inspection.

---

## 4. Staging Teardown & Cost Halting (When Testing Concludes)

Once staging tests pass and the release is promoted:

### Automated Teardown
```bash
# Destroy Droplet(s) immediately stopping compute billing
./scripts/staging.sh down --droplet core
./scripts/staging.sh down --droplet admin
./scripts/staging.sh down --all

# Capture updated golden snapshots and prune obsolete versions (retaining latest 2) before destroying
./scripts/staging.sh down --all --save-snapshot --prune 2 --yes
```

---

## 5. Automated TTL Reaper (`scripts/staging-reaper.sh`)

To protect the infrastructure budget against forgotten or orphaned staging Droplets (which incur $0.071/hr for Core and $0.036/hr for Admin), the platform enforces an automated TTL reaper:

```bash
# Preview dangling droplets older than 2 hours without modifying cloud state
./scripts/staging-reaper.sh --dry-run

# Run reaper with custom TTL threshold (e.g., 4 hours)
./scripts/staging-reaper.sh --max-age 4

# Run reaper and skip snapshot creation before droplet destruction
./scripts/staging-reaper.sh --max-age 2 --no-snapshot
```

### Scheduled Cron Automation
Operators can schedule an hourly cron job on a management host or local workstation to automatically reap expired staging nodes:
```cron
# Reaps any staging droplet running longer than 4 hours every hour on the hour
0 * * * * /opt/alldare/scripts/staging-reaper.sh --max-age 4 >> /var/log/alldare-staging-reaper.log 2>&1
```

### GitHub Actions Workflow Automation
The [`staging-lifecycle.yml`](file:///.github/workflows/staging-lifecycle.yml) workflow runs on an automated hourly cron (`0 * * * *`) and supports manual invocation with `action: reap`, ensuring dangling droplets are terminated and golden snapshots preserved automatically.

---

## Related References
- Production Provisioning Runbook: [`production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md)
- Admin Droplet Architecture: [`admin_droplet_infrastructure_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/admin_droplet_infrastructure_design.md)
- Master Infrastructure Plan: [`master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md)
- Deployment Strategy Design: [`deployment_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/deployment_design.md)
