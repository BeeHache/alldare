# Ephemeral Staging Environment Runbook (Snapshot & Destroy)

This runbook defines the operational procedures for managing Alldare's on-demand staging environment using the **Ephemeral On-Demand Staging Strategy (Snapshot & Destroy)**.

To maintain 100% production parity without incurring 24/7 compute costs ($48/mo) for an idle staging node, the platform operates staging on-demand:
- **Cost Efficiency:** DigitalOcean charges the full hourly rate for powered-off Droplets ($48/mo), but charges only **$0.06/GB/month** for disk snapshots (~$0.60–$1.20/mo). Destroying the staging Droplet between testing sprints reduces non-production compute expenses by **~98%**.
- **Speed to Test:** Spinning up a Droplet directly from a snapshot takes **< 2 minutes** with all Docker images, configs, and dependencies ready to execute.

```mermaid
flowchart TD
    subgraph IdleState ["Idle / Inactive State (~$0.60/mo)"]
        SNAP["Golden Snapshot<br/>(alldare-staging-golden-vX)"]
    end

    subgraph ActiveSprint ["Active Pre-Release Testing (~$0.071/hr)"]
        SNAP -->|1. Create Droplet from Snapshot| BOOT["Boot Droplet Staging<br/>(s-4vcpu-8gb or s-2vcpu-4gb)"]
        BOOT -->|2. Pull & Update Master| RUN["Run docker compose up -d<br/>Execute smoke-test-phase0.sh"]
        RUN -->|3. Test Results Validated| VERIF["✅ Staging Passes All Checks"]
    end

    subgraph TeardownState ["Teardown & Cost Elimination"]
        VERIF -->|4. Capture Updated Snapshot| NEWSNAP["Save Snapshot<br/>(alldare-staging-golden-vX+1)"]
        NEWSNAP -->|5. Destroy Droplet| DESTROY["Destroy Staging Droplet<br/>(Compute Billing Immediately Halts)"]
        DESTROY --> SNAP
    end
```

---

## Automated Staging Lifecycle CLI (`scripts/staging.sh`)

The platform provides a unified CLI helper script, [`scripts/staging.sh`](file:///home/ben/Projects/alldare/scripts/staging.sh), which automates all procedures in this runbook:

```bash
# Check status of staging droplet and snapshot inventory
./scripts/staging.sh status

# Spin up staging node from latest snapshot, update DNS, and deploy trunk
./scripts/staging.sh up

# Run automated smoke test suite against staging
./scripts/staging.sh test

# Destroy staging node to halt compute billing (optional --save-snapshot)
./scripts/staging.sh down --save-snapshot --yes

# Preview any action without executing cloud changes
./scripts/staging.sh up --dry-run
```

---

## 1. Initial Staging Setup & Golden Snapshot Creation (One-Time)

### Automated Setup
```bash
./scripts/staging.sh setup
```

### Manual Execution Procedures
1. **Provision Staging Node:**
   - Create Droplet `alldare-staging` (`s-4vcpu-8gb` or `s-2vcpu-4gb`) in `nyc3` attached to `alldare-vpc-nyc3`.
   - Mount staging `.env` configuration (pointing to staging database / test secrets).
   - Configure UFW firewall allowing Cloudflare and admin SSH.

2. **Pre-Cache Docker Images & Dependencies:**
   - Clone platform repositories and build/pull all service containers.
   - Run [`scripts/smoke-test-phase0.sh`](file:///home/ben/Projects/alldare/scripts/smoke-test-phase0.sh) to confirm 100% test pass rate.

3. **Capture Initial Golden Snapshot:**
   - Power off the Droplet: `poweroff`.
   - In DigitalOcean Console $\rightarrow$ **Images** $\rightarrow$ **Snapshots** (or via `doctl compute droplet-action snapshot <DROPLET_ID> --snapshot-name alldare-staging-golden-v1`).
   - Destroy the Droplet: Click **Destroy** (select "Destroy Droplet").

---

## 2. On-Demand Spin-Up from Snapshot (When Testing is Needed)

When a major release or infrastructure change requires pre-production staging verification:

### Automated Spin-Up
```bash
./scripts/staging.sh up
```

### Manual Execution Procedures
1. **Launch from Snapshot:**
   - In DigitalOcean Console: **Images** $\rightarrow$ **Snapshots** $\rightarrow$ Find `alldare-staging-golden-vX` $\rightarrow$ **More** $\rightarrow$ **Create Droplet**.
   - Select size (`s-4vcpu-8gb` for load/perf testing or `s-2vcpu-4gb` for standard validation).
   - Ensure VPC is set to `alldare-vpc-nyc3`.

2. **Update DNS (Cloudflare):**
   - Point `staging.alldare.online`, `api-staging.alldare.online`, `podcasts-staging.alldare.online`, `media-staging.alldare.online`, and `cdn-staging.alldare.online` DNS `A` records to the new Staging Droplet IP:
     ```bash
     ./scripts/cloudflare.sh set-record staging <STAGING_DROPLET_IP>
     ./scripts/cloudflare.sh set-record api-staging <STAGING_DROPLET_IP>
     ./scripts/cloudflare.sh set-record podcasts-staging <STAGING_DROPLET_IP>
     ./scripts/cloudflare.sh set-record media-staging <STAGING_DROPLET_IP>
     ./scripts/cloudflare.sh set-record cdn-staging <STAGING_DROPLET_IP>
     ```

3. **Deploy Latest Trunk (`master`):**
   - SSH into the staging node:
     ```bash
     ssh root@<STAGING_DROPLET_IP>
     cd /opt/alldare
     git pull origin master
     cd alldare-infrastructure/droplet-a-core
     docker compose -f docker-compose.prod.yml pull
     docker compose -f docker-compose.prod.yml up -d
     ```

4. **Run Automated Smoke Suite:**
   - Execute [`scripts/smoke-test-phase0.sh`](file:///home/ben/Projects/alldare/scripts/smoke-test-phase0.sh) to certify operational health.

---

## 3. Staging Teardown & Cost Halting (When Testing Concludes)

Once staging tests pass and the release is promoted to production:

### Automated Teardown
```bash
# Destroy Droplet immediately stopping compute billing
./scripts/staging.sh down

# Capture an updated snapshot and prune obsolete snapshots (keeping latest 2) before destroying
./scripts/staging.sh down --save-snapshot --prune 2 --yes
```

### Manual Execution Procedures
1. **(Optional) Capture New Golden Snapshot:**
   - If base system dependencies, OS packages, or base Docker configurations changed:
     ```bash
     doctl compute droplet-action snapshot <STAGING_DROPLET_ID> --snapshot-name alldare-staging-golden-$(date +%Y%m%d)
     ```
   - Delete obsolete prior snapshots to conserve storage space.

2. **Destroy Staging Droplet:**
   - In DO Console: **Droplets** $\rightarrow$ `alldare-staging` $\rightarrow$ **Destroy** $\rightarrow$ Confirm.
   - DigitalOcean compute billing stops immediately. Snapshot storage remains at ~$0.60–$1.20/month.

---

## Related References
- Production Provisioning Runbook: [`production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md)
- Master Infrastructure Plan: [`master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md)
- Deployment Strategy Design: [`deployment_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/deployment_design.md)
