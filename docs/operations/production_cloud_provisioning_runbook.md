# Master Production Cloud Provisioning & Deployment Runbook (Phase 0)

This runbook provides the terminal execution instructions for deploying the Alldare Platform to **DigitalOcean** under the **Option C (Containerized Droplet + Managed DB + Spaces CDN)** architecture defined in the architectural plan [`production_cloud_provisioning_and_deployment_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/production_cloud_provisioning_and_deployment_plan.md) and [`master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md).

For ephemeral staging operations, refer to the [`ephemeral_staging_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/ephemeral_staging_runbook.md). For operational smoke testing and verification, refer to [`operational_verification_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/operational_verification_runbook.md). For rollback and disaster recovery, refer to [`rollback_and_disaster_recovery_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/rollback_and_disaster_recovery_runbook.md).

---

## Automated Production Management CLI (`scripts/production.sh`)

The platform provides a unified CLI helper script, [`scripts/production.sh`](file:///home/ben/Projects/alldare/scripts/production.sh), which automates all procedures in this runbook:

```bash
# Display live production operational dashboard
./scripts/production.sh status

# Run end-to-end cloud provisioning across all 5 phases (with confirmation checkpoints)
./scripts/production.sh provision --stack phase0

# Execute a single provisioning phase (e.g., Phase 1 DO resources or Phase 3 UFW hardening)
./scripts/production.sh provision --phase 1
./scripts/production.sh provision --phase 3

# Deploy latest trunk to production with automated pre-flight database backup and health check
./scripts/production.sh deploy --stack phase0

# Deploy exclusively to Droplet A or Droplet B
./scripts/production.sh deploy --target a
./scripts/production.sh deploy --target b

# Execute deep production verification (SSL check, UFW IP bypass drop, and 15-check smoke suite)
./scripts/production.sh verify

# Roll back the stack to a Git commit SHA or roll back a single microservice container
./scripts/production.sh rollback --commit <SHA>
./scripts/production.sh rollback --service auth --tag <IMAGE_TAG>

# Trigger an immediate database cluster backup
./scripts/production.sh backup
```

---

## Phased Execution Runbook

### Phase 1: Cloud Resource Provisioning (DigitalOcean)

#### Automated Execution
```bash
./scripts/production.sh provision --phase 1
```

#### Manual Execution Steps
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

6. **Create Droplet B (Staff Operations Node):**
   - Image: Ubuntu 24.04 LTS x64
   - Size: `s-1vcpu-2gb` ($12/mo)
   - Region: `nyc3` (attached to `alldare-vpc-nyc3`)
   - Tags: `alldare-admin`, `production`, `admin`

---

### Phase 2: Cloudflare Edge & TLS Origin Setup

#### Automated Execution
```bash
# Provision Cloudflare Phase 2 via master lifecycle script
./scripts/production.sh provision --phase 2

# Or manage individual records and SSL settings via dedicated Cloudflare CLI
./scripts/cloudflare.sh status
./scripts/cloudflare.sh set-record @ <DROPLET_A_IP>
./scripts/cloudflare.sh set-record publisher alldare.online --type CNAME
./scripts/cloudflare.sh set-record api alldare.online --type CNAME
./scripts/cloudflare.sh set-record podcasts alldare.online --type CNAME
./scripts/cloudflare.sh set-record cdn <SPACES_ENDPOINT> --type CNAME
./scripts/cloudflare.sh ssl strict
./scripts/cloudflare.sh ssl origin-pull on
```

#### Manual Execution Steps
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

#### Automated Execution
```bash
./scripts/production.sh provision --phase 3
```

#### Manual Execution Steps
1. **Install Base Packages & Docker Engine:**
   - Install `docker-ce`, `docker-compose-plugin`, `curl`, `jq`, `ufw`, `fail2ban`.

2. **Enforce Cloudflare-Only Ingress via UFW:**
   - Transfer [`scripts/sync-cloudflare-ufw.sh`](file:///home/ben/Projects/alldare/scripts/sync-cloudflare-ufw.sh) to Droplet A.
   - Execute script to fetch real-time Cloudflare IPv4/IPv6 CIDRs and restrict ports 80/443 exclusively to Cloudflare edge proxies:
     ```bash
     sudo ./scripts/sync-cloudflare-ufw.sh
     ```
   - Restrict port 22 (SSH) to administrator IP or Tailscale.

3. **Configure Droplet B Perimeter (Zero Public Ports):**
   - Apply DigitalOcean Cloud Firewall rule dropping all inbound `0.0.0.0/0`.
   - Authenticate the Tailscale WireGuard daemon:
     ```bash
     tailscale up --ssh
     ```

4. **Install Host Logrotate Policy:**
   - Copy [`alldare-infrastructure/monitoring/logrotate/alldare-audit.conf`](file:///home/ben/Projects/alldare/alldare-infrastructure/monitoring/logrotate/alldare-audit.conf) to `/etc/logrotate.d/alldare-audit`.
   - Verify 90-day archive retention is active.

---

### Phase 4: Production Keys & Secret Management

#### Automated Execution
```bash
./scripts/production.sh provision --phase 4
```

#### Manual Execution Steps
1. **Generate Production RSA JWT Signing Key Pair:**
   - Run [`alldare-infrastructure/scripts/generate-prod-keys.sh`](file:///home/ben/Projects/alldare/alldare-infrastructure/scripts/generate-prod-keys.sh) to generate 2048-bit RSA keys (`private.pem`, `public.pem`).
   - Restrict file permissions: `chmod 400 private.pem`.

2. **Prepare Production Environment File (`.env.production`):**
   - Populate database connection strings using Managed Postgres VPC private hostnames (`private-db-...`).
   - Configure live Stripe webhook secrets (`STRIPE_WEBHOOK_SECRET`) and API keys.
   - Configure live Twilio production credentials (`TWILIO_ACCOUNT_SID`, `TWILIO_AUTH_TOKEN`, `TWILIO_FROM_NUMBER`) with spending limits.
   - Configure internal secrets: `GATEWAY_INTERNAL_SECRET`, `ALLDARE_VAULT_SECRET`, `REDIS_PASSWORD`.
   - For Droplet B, prepare `.env.admin.production` with staff configuration.

---

### Phase 5: Container Orchestration & Service Startup

#### Automated Execution
```bash
# Deploy Phase 0 (Publisher & Open RSS)
./scripts/production.sh deploy --stack phase0

# Deploy Phase 1 Core (Full Platform)
./scripts/production.sh deploy --stack core
```

#### Manual Execution Steps
1. **Execute Pre-Migration Cluster Snapshot:**
   - Before launching or updating containers that execute Flyway database migrations:
     ```bash
     cd /opt/alldare/alldare-infrastructure/scripts
     ./backup-db.sh cluster
     ```

2. **Deploy Production Compose Stack:**
   - For Phase 0 (Publisher Studio & Open RSS):
     ```bash
     cd /opt/alldare/alldare-infrastructure/droplet-phase0
     docker compose -f docker-compose.prod.yml up -d
     ```
   - For Core Platform (Full timelines & fanout):
     ```bash
     cd /opt/alldare/alldare-infrastructure/droplet-a-core
     docker compose -f docker-compose.prod.yml up -d
     ```
   - For Droplet B (Staff Operations Node):
     ```bash
     cd /opt/alldare/alldare-infrastructure/droplet-b-admin
     docker compose -f docker-compose.prod.yml up -d
     ```

3. **Database Schema Migration & Health Verification:**
   - Microservices initialize Flyway migrations automatically upon startup.
   - Verify all service health endpoints report `UP`:
     ```bash
     docker compose ps
     ```

---

### Phase 6: Post-Deployment Verification & Smoke Testing

#### Automated Execution
```bash
./scripts/production.sh verify
```

#### Manual Execution Steps
1. **Verify Ingress & SSL:**
   - `curl -I https://alldare.online/health` $\rightarrow$ `HTTP/2 200`.
   - Test non-Cloudflare direct IP bypass: `curl -I http://<DROPLET_IP>:80/` $\rightarrow$ Connection timeout / UFW dropped.

2. **Execute Full Smoke Test Suite:**
   - Execute [`scripts/smoke-test-phase0.sh`](file:///home/ben/Projects/alldare/scripts/smoke-test-phase0.sh) against the production domain to verify operational readiness:
     - Auth token issuance & JWKS rotation
     - Post creation, syndication, and timelines
     - Audio/video transcoding and MinIO/Spaces upload
     - S3 presigned URL authorization and tamper resistance
     - Incident alerting & 90-day audit trail configuration
     - Rollback, disaster recovery, and selective table restoration drills

---

### Phase 7: Production Node Shutdown & Teardown Lifecycle

Operators can manage the compute lifecycle and cost profile of production droplets using [`scripts/production.sh`](file:///home/ben/Projects/alldare/scripts/production.sh):

#### 1. Graceful Power-Off (`stop`)
Shuts down Droplet operating systems via ACPI while keeping disks, configurations, and public IPs intact:
```bash
# Power off both Droplets (A & B)
./scripts/production.sh stop

# Power off Droplet A or B only
./scripts/production.sh stop --target a
./scripts/production.sh stop --target b
```
> [!NOTE]
> DigitalOcean continues hourly billing for powered-off Droplets until destroyed. To turn them back on: `doctl compute droplet-action power-on <ID>`.

#### 2. Compute Teardown & Billing Halt (`down`)
Destroys production Droplets to halt compute billing, automatically taking a pre-flight database backup:
```bash
# Standard compute teardown (takes pre-flight DB backup, destroys Droplets, preserves Managed PG)
./scripts/production.sh down -y

# Teardown with updated golden snapshot
./scripts/production.sh down --save-snapshot -y

# Zero-cost complete teardown (destroys Droplets AND deletes Managed PostgreSQL cluster)
./scripts/production.sh down --save-snapshot --destroy-db -y
```
