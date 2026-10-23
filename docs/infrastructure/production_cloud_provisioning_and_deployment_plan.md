# Master Production Cloud Provisioning & Deployment Runbook (Phase 0)

## 1. Executive Summary & Topology
This runbook provides the step-by-step execution plan for deploying the Alldare Platform to **DigitalOcean** under the **Option C (Containerized Droplet + Managed DB + Spaces CDN)** architecture defined in [`deployment_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/deployment_design.md) and [`master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md).

* **Target Cloud Provider:** DigitalOcean (Region: `nyc3`)
* **Edge Ingress & CDN:** Cloudflare (Full Strict TLS + Origin Shielding)
* **Monthly Infrastructure Budget:** ~$79.48 / month ($80 break-even target)
  - Droplet A (4 vCPU / 8 GB RAM): ~$48.00 / mo
  - Managed PostgreSQL 16 (1 vCPU / 1 GB RAM / 10 GB NVMe base): ~$15.00 / mo
  - DigitalOcean Spaces S3 (250 GB + 1 TB CDN egress): $5.00 / mo
  - Backups & Cloud Firewall: Included

```mermaid
flowchart TD
    subgraph Internet["Public Internet & Clients"]
        Clients["Mobile & Web Clients<br/>(iOS, Android, Angular)"]
    end

    subgraph Cloudflare["Cloudflare Edge Network"]
        CF_DNS["DNS: alldare.online<br/>(Proxied ☁️)"]
        CF_WAF["Cloudflare WAF & DDoS<br/>(Full Strict SSL)"]
        CF_CDN["Edge CDN Caching"]
    end

    subgraph DO_Cloud["DigitalOcean Cloud (Region: nyc3)"]
        subgraph VPC["Private VPC (10.106.0.0/16)"]
            subgraph DropletA["Droplet A (Core Node - 8 GB RAM)"]
                UFW["UFW Firewall<br/>(Cloudflare IPs Only)"]
                Gateway["OpenResty Gateway<br/>(Port 80/443, SSL Term)"]
                BFF["alldare-api (BFF)"]
                Services["10× Spring Boot Microservices<br/>(auth, posts, feeds, media, etc.)"]
                Stores["Backing Stores<br/>(Valkey 8.0, Apache Kvrocks, ClickHouse)"]
            end
            ManagedDB[("DO Managed Postgres 16<br/>(SSL Required, Private VPC IP)")]
        end
        SpacesS3[("DO Spaces S3 Object Storage<br/>(alldare-media-prod + CDN)")]
    end

    Clients --> CF_DNS
    CF_DNS --> CF_WAF
    CF_WAF --> CF_CDN
    CF_CDN -->|HTTPS Origin Shielding| UFW
    UFW --> Gateway
    Gateway --> BFF
    BFF --> Services
    Services --> Stores
    Services --> ManagedDB
    Services --> SpacesS3
```

---

## 2. Phased Deployment Plan

### Phase 1: Cloud Resource Provisioning (DigitalOcean)
1. **Initialize DigitalOcean CLI (`doctl`):**
   ```bash
   doctl auth init --token <DO_API_TOKEN>
   ```
2. **Create Private VPC Network:**
   ```bash
   doctl vpcs create --name alldare-vpc-nyc3 --region nyc3 --ip-range 10.106.0.0/16
   ```
3. **Provision Managed PostgreSQL 16 Cluster:**
   - Version: PostgreSQL 16
   - Size: `db-s-1vcpu-1gb` (or `db-s-1vcpu-2gb`) in `nyc3` attached to `alldare-vpc-nyc3`.
   - Create logical databases: `alldare_auth`, `alldare_posts`, `alldare_profiles`, `alldare_comments`, `alldare_media`, `alldare_financial`, `alldare_podcasts`, `alldare_statistics`, `unleash`.
   - Download the cluster CA certificate (`ca-certificate.crt`).
4. **Provision Spaces Object Storage (`alldare-media-prod`):**
   - Create bucket in `nyc3` with Spaces CDN enabled.
   - Execute [`alldare-infrastructure/scripts/configure-do-spaces.sh`](file:///home/ben/Projects/alldare/alldare-infrastructure/scripts/configure-do-spaces.sh) to apply default-private permissions, public `/public/*` access, and 1-day `temp/` lifecycle purging.
5. **Create Droplet A (Core Services):**
   - Image: Ubuntu 24.04 LTS x64
   - Size: `s-4vcpu-8gb` ($48/mo)
   - Region: `nyc3` (attached to `alldare-vpc-nyc3`)
   - Tags: `alldare-core`, `production`
   - SSH Keys: Authorized administrator keys only.

---

### Phase 2: Cloudflare Edge & TLS Origin Setup
1. **Cloudflare DNS Configuration:**
   - `A` record: `alldare.online` $\rightarrow$ Droplet A Public IP (Proxied ☁️) — *Serves "Coming Soon" landing page*.
   - `CNAME`: `www.alldare.online` $\rightarrow$ `alldare.online` (Proxied ☁️) — *HTTP 301 Redirect to alldare.online*.
   - `CNAME`: `publisher.alldare.online` $\rightarrow$ `alldare.online` (Proxied ☁️) — *Serves Creator Publishing Studio SPA*.
   - `CNAME`: `api.alldare.online` $\rightarrow$ `alldare.online` (Proxied ☁️) — *Serves REST API Gateway / BFF*.
   - `CNAME`: `podcasts.alldare.online` $\rightarrow$ `alldare.online` (Proxied ☁️) — *Serves Open RSS/Atom & Streaming Proxy*.
   - `CNAME`: `cdn.alldare.online` $\rightarrow$ DO Spaces CDN endpoint (Proxied ☁️) — *Direct S3 Media Delivery*.
   - `CNAME`: `media.alldare.online` $\rightarrow$ `cdn.alldare.online` (Proxied ☁️) — *Media CDN Alias*.
2. **Origin CA Certificate Generation:**
   - Generate a 15-year Cloudflare Origin Certificate for `*.alldare.online` and `alldare.online`.
   - Save to `/app/certs/origin.crt` and `/app/certs/origin.key` on Droplet A.
3. **SSL/TLS Mode:**
   - Set Cloudflare SSL/TLS encryption mode to **Full (Strict)**.
   - Enable **Authenticated Origin Pulls (AOP)** so origin accepts requests only signed by Cloudflare.

---

### Phase 3: Droplet OS Hardening & Perimeter Defense
1. **Install Base Packages & Docker Engine:**
   - Install `docker-ce`, `docker-compose-plugin`, `curl`, `jq`, `ufw`, `fail2ban`.
2. **Enforce Cloudflare-Only Ingress via UFW:**
   - Transfer [`scripts/sync-cloudflare-ufw.sh`](file:///home/ben/Projects/alldare/scripts/sync-cloudflare-ufw.sh) to Droplet A.
   - Execute script to fetch real-time Cloudflare IPv4/IPv6 CIDRs and restrict ports 80/443 exclusively to Cloudflare edge proxies.
   - Restrict port 22 (SSH) to administrator IP or Tailscale.
3. **Install Host Logrotate Policy:**
   - Copy [`alldare-infrastructure/monitoring/logrotate/alldare-audit.conf`](file:///home/ben/Projects/alldare/alldare-infrastructure/monitoring/logrotate/alldare-audit.conf) to `/etc/logrotate.d/alldare-audit`.
   - Verify 90-day archive retention is active.

---

### Phase 4: Production Keys & Secret Management
1. **Generate Production RSA JWT Signing Key Pair:**
   - Run [`alldare-infrastructure/scripts/generate-prod-keys.sh`](file:///home/ben/Projects/alldare/alldare-infrastructure/scripts/generate-prod-keys.sh) to generate 2048-bit RSA keys (`private.pem`, `public.pem`).
   - Restrict file permissions: `chmod 400 private.pem`.
2. **Prepare Production Environment File (`.env.prod`):**
   - Populate database connection strings using Managed Postgres VPC private hostnames (`private-db-...`).
   - Configure live Stripe webhook secrets (`STRIPE_WEBHOOK_SECRET`) and API keys.
   - Configure live Twilio production credentials (`TWILIO_ACCOUNT_SID`, `TWILIO_AUTH_TOKEN`, `TWILIO_FROM_NUMBER`) with spending limits.
   - Configure internal secrets: `GATEWAY_INTERNAL_SECRET`, `ALLDARE_VAULT_SECRET`, `REDIS_PASSWORD`.

---

### Phase 5: Container Orchestration & Service Startup
1. **Execute Pre-Migration Cluster Snapshot:**
   - Before launching or updating containers that execute Flyway database migrations:
     ```bash
     cd /opt/alldare/alldare-infrastructure/scripts
     ./backup-db.sh cluster
     ```
2. **Deploy Production Compose Stack:**
   - Checkout repository code on Droplet A under `/opt/alldare/alldare-infrastructure`.
   - Launch backing stores and core services:
     ```bash
     cd /opt/alldare/alldare-infrastructure/droplet-a-core
     docker compose -f docker-compose.prod.yml up -d
     ```
3. **Database Schema Migration & Health Verification:**
   - Microservices initialize Flyway migrations automatically upon startup.
   - Verify all service health endpoints report `UP`:
     ```bash
     docker compose -f docker-compose.prod.yml ps
     ```

---

### Phase 6: Post-Deployment Verification & Smoke Testing
1. **Verify Ingress & SSL:**
   - `curl -I https://alldare.online/health` $\rightarrow$ `HTTP/2 200`.
   - Test non-Cloudflare direct IP bypass: `curl -I http://<DROPLET_IP>:80/` $\rightarrow$ Connection timeout / UFW dropped.
2. **Execute Full Smoke Test Suite:**
   - Execute [`scripts/smoke-test-phase0.sh`](file:///home/ben/Projects/alldare/scripts/smoke-test-phase0.sh) against the production domain to verify all 15 operational checks:
     - Auth token issuance & JWKS rotation
     - Post creation, syndication, and timelines
     - Audio/video transcoding and MinIO/Spaces upload
     - S3 presigned URL authorization and tamper resistance
     - Incident alerting & 90-day audit trail configuration
     - Rollback, disaster recovery, and selective table restoration drills

---

### Phase 7: Ephemeral Staging Environment Operations (Snapshot & Destroy Runbook)

To maintain 100% production parity without incurring 24/7 compute costs ($48/mo) for an idle staging node, the platform operates an **Ephemeral On-Demand Staging Strategy (Snapshot & Destroy)**:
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
        RUN -->|3. Test Results Validated| VERIF[✅ Staging Passes All Checks]
    end

    subgraph TeardownState ["Teardown & Cost Elimination"]
        VERIF -->|4. Capture Updated Snapshot| NEWSNAP["Save Snapshot<br/>(alldare-staging-golden-vX+1)"]
        NEWSNAP -->|5. Destroy Droplet| DESTROY["Destroy Staging Droplet<br/>(Compute Billing Immediately Halts)"]
        DESTROY --> SNAP
    end
```

#### 7.1 Initial Staging Setup & Golden Snapshot Creation (One-Time)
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

#### 7.2 On-Demand Spin-Up from Snapshot (When Testing is Needed)
When a major release or infrastructure change requires pre-production staging verification:
1. **Launch from Snapshot:**
   - In DigitalOcean Console: **Images** $\rightarrow$ **Snapshots** $\rightarrow$ Find `alldare-staging-golden-vX` $\rightarrow$ **More** $\rightarrow$ **Create Droplet**.
   - Select size (`s-4vcpu-8gb` for load/perf testing or `s-2vcpu-4gb` for standard validation).
   - Ensure VPC is set to `alldare-vpc-nyc3`.
2. **Update DNS (Cloudflare):**
   - Point `staging.alldare.online` and `staging-api.alldare.online` DNS `A` records to the new Staging Droplet IP.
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

#### 7.3 Staging Teardown & Cost Halting (When Testing Concludes)
Once staging tests pass and the release is promoted to production:
1. **(Optional) Capture New Golden Snapshot:**
   - If base system dependencies, OS packages, or base Docker configurations changed:
     ```bash
     doctl compute droplet-action snapshot <STAGING_DROPLET_ID> --snapshot-name alldare-staging-golden-$(date +%Y%m%d)
     ```
   - Delete obsolete prior snapshots to conserve storage space.
2. **Destroy Staging Droplet:**
   - In DO Console: **Droplets** $\rightarrow$ `alldare-staging` $\rightarrow$ **Destroy** $\rightarrow$ Confirm.
   - DigitalOcean compute billing stops immediately. Snapshot storage remains at ~$0.60–$1.20/month.

