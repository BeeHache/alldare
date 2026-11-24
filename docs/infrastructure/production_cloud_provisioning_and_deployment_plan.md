# Master Production Cloud Provisioning & Deployment Plan (Phase 0)

## 1. Executive Summary & Topology
This document defines the architectural plan, sizing specifications, and deployment topology for provisioning the Alldare Platform on **DigitalOcean** under the **Option C (Containerized Droplet + Managed DB + Spaces CDN)** architecture defined in [`deployment_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/deployment_design.md) and [`master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md).

> [!NOTE]
> For step-by-step terminal execution commands and operational rollout procedures, refer to the dedicated **[`production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md)**. For staging operations, refer to the **[`ephemeral_staging_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/ephemeral_staging_runbook.md)**.

* **Target Cloud Provider:** DigitalOcean (Region: `nyc3`)
* **Edge Ingress & CDN:** Cloudflare (Full Strict TLS + Origin Shielding)
* **Monthly Dual-Droplet Infrastructure Budget:** ~$92.60 – $93.20 / month *(~$68.60 / mo single-droplet Phase 0 option)*
  - Droplet A — Core Public Platform (`s-4vcpu-8gb`, 4 vCPU / 8 GB RAM): $48.00 / mo
  - Droplet B — Air-Gapped Staff Admin & Monitoring (`s-2vcpu-4gb`, 2 vCPU / 4 GB RAM): $24.00 / mo
  - Managed PostgreSQL 16 (1 vCPU / 1 GB RAM / 10 GB NVMe base): $15.00 / mo
  - DigitalOcean Spaces S3 (250 GB + 1 TB CDN egress across `alldare-media-prod` & `alldare-logs-prod`): $5.00 / mo
  - Ephemeral Staging Golden Snapshots (~10–20 GB @ $0.06/GB/mo): ~$0.60 – $1.20 / mo
  - Private VPC (`10.106.0.0/16`), Cloud Firewalls & Tailscale Mesh: Included ($0.00 / mo)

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

## 2. Phased Deployment Plan Overview

The rollout follows a structured 7-phase deployment sequence. Terminal commands and execution steps are maintained in the operations runbooks:

### Phase 1: Cloud Resource Provisioning (DigitalOcean)
- **Scope:** Initialization of DigitalOcean CLI (`doctl`), provisioning the isolated `10.106.0.0/16` Private VPC network in `nyc3`, spinning up the DO Managed PostgreSQL 16 database cluster with isolated logical databases, provisioning Spaces S3 Object Storage (`alldare-media-prod` + `alldare-logs-prod`) with Spaces CDN enabled, and creating Droplet A (`s-4vcpu-8gb`) alongside air-gapped Droplet B (`s-2vcpu-4gb`).
- **Runbook Procedures:** See [Phase 1 in `production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md#phase-1-cloud-resource-provisioning-digitalocean).

### Phase 2: Cloudflare Edge & TLS Origin Setup
- **Scope:** Cloudflare DNS routing (`alldare.online`, `www`, `publisher`, `api`, `podcasts`, `cdn`, and `media`), generation of 15-year Cloudflare Origin Certificates, and enabling Full (Strict) SSL with Authenticated Origin Pulls (AOP).
- **Runbook Procedures:** See [Phase 2 in `production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md#phase-2-cloudflare-edge--tls-origin-setup).

### Phase 3: Droplet OS Hardening & Perimeter Defense
- **Scope:** Installation of Docker Engine, dynamic synchronization of Cloudflare IPv4/IPv6 CIDRs into UFW (`sync-cloudflare-ufw.sh`), restricting SSH access to administrator/Tailscale IPs, and establishing the 90-day log rotation audit policy (`alldare-audit.conf`).
- **Runbook Procedures:** See [Phase 3 in `production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md#phase-3-droplet-os-hardening--perimeter-defense).

### Phase 4: Production Keys & Secret Management
- **Scope:** Generating production 2048-bit RSA JWT signing keys (`generate-prod-keys.sh`), mounting secure file permissions (`chmod 400`), and populating `.env.prod` with Managed Postgres VPC endpoints, Stripe secrets, and Twilio credentials.
- **Runbook Procedures:** See [Phase 4 in `production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md#phase-4-production-keys--secret-management).

### Phase 5: Container Orchestration & Service Startup
- **Scope:** Pre-migration cluster database snapshots (`backup-db.sh cluster`), deploying the production Docker Compose stack on Droplet A, and automated Flyway schema initialization across all Spring Boot microservices.
- **Runbook Procedures:** See [Phase 5 in `production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md#phase-5-container-orchestration--service-startup).

### Phase 6: Post-Deployment Verification & Smoke Testing
- **Scope:** Edge ingress and SSL validation, direct IP ingress blocking verification, and end-to-end operational execution of the automated test suite (`smoke-test-phase0.sh`).
- **Runbook Procedures:** See [Phase 6 in `production_cloud_provisioning_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/production_cloud_provisioning_runbook.md#phase-6-post-deployment-verification--smoke-testing).

### Phase 7: Ephemeral Staging Operations (Snapshot & Destroy)
- **Scope:** Cost-optimized on-demand staging environment lifecycle using golden snapshots (`alldare-staging-golden-vX`) to achieve 100% production parity while reducing non-production compute expenses by ~98%.
- **Runbook Procedures:** See [`ephemeral_staging_runbook.md`](file:///home/ben/Projects/alldare/docs/operations/ephemeral_staging_runbook.md).
