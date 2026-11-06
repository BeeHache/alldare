# Master Production Cloud Provisioning & Deployment Runbook (Phase 0)

This runbook provides the step-by-step terminal execution instructions for deploying the Alldare Platform to **DigitalOcean** under the **Option C (Containerized Droplet + Managed DB + Spaces CDN)** architecture defined in the architectural plan [`production_cloud_provisioning_and_deployment_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/production_cloud_provisioning_and_deployment_plan.md) and [`master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md).

For ephemeral staging operations, refer to the [`ephemeral_staging_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/ephemeral_staging_runbook.md). For operational smoke testing and verification, refer to [`operational_verification_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/operational_verification_runbook.md). For rollback and disaster recovery, refer to [`rollback_and_disaster_recovery_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/rollback_and_disaster_recovery_runbook.md).

---

## Phased Execution Runbook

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
   - Execute [`scripts/smoke-test-phase0.sh`](file:///home/ben/Projects/alldare/scripts/smoke-test-phase0.sh) against the production domain to verify operational readiness:
     - Auth token issuance & JWKS rotation
     - Post creation, syndication, and timelines
     - Audio/video transcoding and MinIO/Spaces upload
     - S3 presigned URL authorization and tamper resistance
     - Incident alerting & 90-day audit trail configuration
     - Rollback, disaster recovery, and selective table restoration drills
