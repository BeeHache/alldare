# Master Infrastructure Plan — Harborline Platform

> **Document Status:** Master Architecture & Infrastructure Blueprint  
> **Target Cloud Environment:** DigitalOcean (VPC Network + Managed PostgreSQL + Spaces CDN) & Cloudflare Edge  
> **Security Baseline:** Zero-Trust Ingress (Cloudflare Access / Tailscale WireGuard) & Air-Gapped Admin Plane  
> **Master References:** [`docs/infrastructure/deployment_design.md`](deployment_design.md), [`docs/infrastructure/admin_droplet_infrastructure_design.md`](admin_droplet_infrastructure_design.md), [`docs/architecture/request_id_distributed_tracing_plan.md`](../architecture/request_id_distributed_tracing_plan.md), [`docs/business/phased_rollout_plan.md`](../business/phased_rollout_plan.md), [`AGENTS.md`](../../AGENTS.md)

---

## 1. Executive Summary & Architectural Philosophy

The Harborline platform infrastructure is engineered around four core tenets:

1. **Extreme Capital Efficiency & Low Break-Even:** By coupling containerized microservices on high-performance compute with managed databases and edge CDN caching, the platform launches with a complete, production-ready Dual-Droplet footprint for **~$92.60 – $93.20 / month**, requiring just **7 creator subscribers** or **21 consumer subscribers** to achieve self-sustaining operational profitability.
2. **Zero-Trust Network Segmentation:** All incoming public traffic terminates at an OpenResty edge gateway with cryptographic RS256 JWT signature verification at the network edge. Internal microservices communicate over high-speed binary **gRPC**, guarded by private secrets (`X-Gateway-Secret`).
3. **Air-Gapped Administrative Control Plane:** Staff operations, analytics aggregation, and moderation tools are physically isolated on a **dedicated Admin Droplet** (`2 vCPU / 4 GB RAM`) residing within a private DigitalOcean VPC (`10.106.0.0/16`) with **zero open public ports (`0.0.0.0/0` dropped)**, accessible exclusively via a private **Tailscale WireGuard Mesh** (`tailscale0`) with SSO and WebAuthn hardware 2FA.
4. **Unified Zero-SaaS Observability & Log Archival:** Droplet A runs a lightweight **Dozzle Remote Agent** (`:7007` over Private VPC) paired with Droplet B's unified Dozzle UI (`/logs/`) for real-time cross-droplet container log tailing, a **Vector** daemon batching compressed JSON logs to DigitalOcean Spaces S3 (`harborline-logs-prod`) for durable retention, and an internal VPC-restricted OpenResty metrics proxy (`:9100`) scraped by Droplet B's **Prometheus & Alertmanager** control plane.

---

## 2. Master System & Cloud Topology

```mermaid
flowchart TB
    subgraph PublicInternet["Public Internet and Clients"]
        CLIENT_WEB["Creators and Consumers (Web UI and Publisher Studio)"]
        CLIENT_MOB["Mobile Clients (Android and iOS)"]
        CLIENT_RSS["Podcast Apps and RSS Readers (Apple, Spotify)"]
        ATTACKER["Port Scanners and Malicious Crawlers"]
    end

    subgraph CloudflarePerimeter["Cloudflare Edge Security and CDN"]
        CF_WAF["Cloudflare Public CDN and WAF (harborline.social)"]
    end

    subgraph TailscaleMesh["Tailscale Encrypted WireGuard Overlay (Private CGNAT 100.x.y.z)"]
        TS_CTRL["Tailscale Coordination Plane (Key Exchange and ACLs)"]
    end

    subgraph DO_VPC["DigitalOcean Private VPC (10.106.0.0/16)"]
        subgraph DropletA["Droplet A: Public Edge and Platform Node (4 vCPU / 8 GB RAM)"]
            GW["harborline-gateway (OpenResty Ports 80/443 Public, 9100 VPC Metrics)"]
            PUB_UI["harborline-publisher (Angular Studio SPA)"]
            WEB_UI["harborline-web (Angular Social SPA)"]
            API_BFF["harborline-api (REST to gRPC BFF Router)"]
            CORE_SVC["Core Java Microservices (auth, podcasts, posts, feeds, comments, media, profiles, financial, notifications, stats)"]
            MSG_KV["Apache Kvrocks (RocksDB Streams) & Valkey 8.0 (Cache)"]
            CH["ClickHouse OLAP (Columnar Analytics Telemetry)"]
            WORKER["harborline-media-worker (FFmpeg Transcoder)"]
            VECTOR["harborline-vector (Gzipped JSON Log Shipper to DO Spaces S3)"]
            DOZZLE_A["dozzle-agent (VPC Port 7007 Live Log Stream)"]
        end

        subgraph DropletB["Droplet B: Air-Gapped Admin Node (2 vCPU / 4 GB RAM)"]
            TS_DAEMON["tailscaled (Outbound WireGuard to Tailnet)"]
            ADMIN_GW["harborline-admin-gateway (Single-Origin Edge Proxy Port 443)"]
            ADMIN_UI["harborline-admin-ui (Dedicated Staff SPA)"]
            ADMIN_API["harborline-admin-api & harborline-admin (Staff BFF & Audit Engine)"]
            DOZZLE_B["dozzle-admin (Unified Live Logs UI /logs/)"]
            PROM["Prometheus & Alertmanager (VPC Metrics Scraper & Alerting)"]
        end

        subgraph ManagedDataLayer["DigitalOcean Managed Data and Storage Layer"]
            DO_PG["DO Managed PostgreSQL 16 (Tenant DBs and Backups)"]
            DO_SPACES["DO Spaces S3 Storage (Media CDN & Compressed Log Archive)"]
        end
    end

    CLIENT_WEB --> CF_WAF
    CLIENT_MOB --> CF_WAF
    CLIENT_RSS --> CF_WAF
    CF_WAF --> GW

    ATTACKER -.->|Blocked by Cloudflare WAF| DropletA
    ATTACKER -.->|Dropped by Cloud Firewall (0.0.0.0/0 Blocked)| DropletB

    GW --> PUB_UI
    GW --> WEB_UI
    GW --> API_BFF
    GW --> DO_SPACES

    API_BFF --> CORE_SVC

    CORE_SVC --> DO_PG
    CORE_SVC --> MSG_KV
    CORE_SVC --> CH
    CORE_SVC --> DO_SPACES
    WORKER --> DO_SPACES
    VECTOR --> DO_SPACES

    STAFF["Platform Engineers and Staff"] --> TS_CTRL
    TS_CTRL --> TS_DAEMON
    TS_DAEMON --> ADMIN_GW
    ADMIN_GW --> ADMIN_UI
    ADMIN_GW --> ADMIN_API
    ADMIN_GW --> DOZZLE_B
    DOZZLE_B -->|Private VPC :7007| DOZZLE_A
    PROM -->|Private VPC :9100| GW
    ADMIN_API -->|Private VPC gRPC :9080-9090| CORE_SVC
    ADMIN_API -->|Private VPC HTTP :8123| CH
    ADMIN_API -->|Private VPC SQL :25060| DO_PG
```

---

## 3. Node & Workload Specification

### 3.1 Droplet A: Public Edge & Platform Node
* **Compute Tier:** 1× DigitalOcean High-Performance Droplet (4 vCPU / 8 GB RAM, 100 GB NVMe SSD) — **$48.00 / month**.
* **Public Ports:** `80` (HTTP &rarr; HTTPS Redirect), `443` (TLS Termination).
* **Included Bandwidth:** **5,000 GB (5 TB)** monthly outbound transfer pool.
* **Component Responsibilities:**
  1. **Edge Ingress (`harborline-gateway`):** OpenResty (Nginx + Lua). Performs edge SSL termination, enforces rate limiting, validates RS256 JWT tokens against cached JWKS, injects verified identity headers (`X-User-ID`, `X-User-Roles`, `X-User-Tier`), and enforces private edge secrets (`X-Gateway-Secret`).
  2. **BFF Gateway (`harborline-api`):** Backend-For-Frontend routing layer translating external REST requests into high-speed internal gRPC calls across the backend mesh.
  3. **Core Microservices (Spring Boot 4.x / Java 25):**
     * [`harborline-auth`](../../harborline-auth): OAuth2 server, token issuance, JWKS provider.
     * [`harborline-podcasts`](../../harborline-podcasts): RSS 2.0 / Atom syndication feeds, Apple Podcasts iTunes XML generator, Strategy B live chunked MP3 streaming proxy.
     * [`harborline-posts`](../../harborline-posts): Post ingestion, interaction records, transactional outbox publishing.
     * [`harborline-statistics`](../../harborline-statistics): Watch-time telemetry, 3-second view verification, ClickHouse aggregation queries.
     * [`harborline-profiles`](../../harborline-profiles): User metadata, creator bios, social graphs.
     * [`harborline-media`](../../harborline-media) & [`harborline-media-worker`](../../harborline-media): S3 upload URL issuance and background FFmpeg transcoding.
     * [`harborline-ads`](../../harborline-ads): Contextual ad matching and second-price auction engine.
  4. **Stateful In-Memory & Analytical Stores:**
     * **Apache Kvrocks & Valkey 8.0:** Apache Kvrocks (`messaging:6379`) for persistent RocksDB streams (`stream:posts`, `stream:media`, `stream:notifications`), and Valkey 8.0 (`cache:6380`) for in-memory timeline caches and session state.
     * **ClickHouse v24:** Columnar analytical database for high-throughput view counts, listen telemetry, and analytics queries.
  5. **Observability & Log Shipping Agents:**
     * **Vector (`harborline-vector`):** Lightweight container log collector shipping gzipped JSON log batches to DigitalOcean Spaces S3 (`harborline-logs-prod`) for durable retention.
     * **Dozzle Agent (`dozzle-agent`):** 32 MB footprint remote log agent bound exclusively to Droplet A's Private VPC IP (`:7007`), streaming live stdout/stderr to Droplet B's unified Dozzle UI (`/logs/`).
     * **VPC Metrics Proxy (`harborline-gateway:9100`):** Internal RFC1918-restricted OpenResty server block exposing `/metrics/<service>` across the platform microservices and host/database exporters for cross-droplet Prometheus scraping.
     * **Host, Container & Database Exporters:**
       * `node-exporter` (`prom/node-exporter:v1.8.2`, `0.10` CPU / `32M` RAM): Host OS CPU, memory, disk, and network telemetry scraped via `/metrics/node`.
       * `cadvisor` (`gcr.io/cadvisor/cadvisor:v0.49.1`, `0.15` CPU / `96M` RAM, `--docker_only=true`, `15s` housekeeping): Per-container CPU, memory, and network I/O metrics scraped via `/metrics/cadvisor`.
       * `postgres-exporter` (`prometheuscommunity/postgres-exporter:v0.16.0`, `0.10` CPU / `32M` RAM, `--auto-discover-databases`, `--exclude-databases=template0,template1`): Managed PostgreSQL metrics scraped via `/metrics/postgres`, dynamically configured through `POSTGRES_EXPORTER_DSN` injected by `scripts/cloud/lib-managed-db.sh`.

---

### 3.2 Droplet B: Air-Gapped Staff Admin & Operations Node
* **Compute Tier:** 1× DigitalOcean Basic Droplet (2 vCPU / 4 GB RAM, 80 GB SSD, `s-2vcpu-4gb`) — **$24.00 / month**.
* **Public Ports:** **NONE.** DigitalOcean Cloud Firewall drops all inbound public traffic (`DROP 0.0.0.0/0`).
* **Ingress Mechanism (Zero-Trust via Tailscale):**
  * Droplet B runs the background **Tailscale** (`tailscaled`) daemon, establishing an outbound encrypted WireGuard connection to the private Tailnet.
  * Access to administrative tools is restricted to authenticated staff workstations on the Tailnet, protected by corporate Google Workspace/GitHub SSO and hardware 2FA (WebAuthn / FIDO2).
  * Lock-in Protection: Uses open-source WireGuard protocol, allowing a seamless zero-client-reconfiguration migration to self-hosted **Headscale** at any time.
* **Component Responsibilities:**
  1. **Single-Origin Admin Edge (`harborline-admin-gateway`):** OpenResty proxy terminating TLS on `tailscale0:443` and unifying access across `/` (Admin SPA), `/api/` (Admin BFF), `/logs/` (Dozzle unified log viewer across Droplets A & B), and `/flags/` (Unleash feature flags).
  2. **Staff UI (`harborline-admin-ui`):** Standalone Angular SPA dedicated solely to staff workflows (Platform Pulse, Master Shows Catalog, XML Validator, User Triage, Transcoder Worker Queue, DMCA Review). Zero administrative code or staff routes are bundled into public client apps.
  3. **Admin BFF & Audit Engine (`harborline-admin-api` & `harborline-admin`):** Back-office orchestration and stateful audit service (`stream:admin:audit`) communicating across an encrypted **Tailscale WireGuard tunnel (`tailscale0`, `100.x.y.z`)** with Droplet A's internal microservices via authenticated gRPC (`:9080–9090`, verified via constant-time `x-gateway-secret` interceptors) and ClickHouse HTTP (`:8123`), backed by PgBouncer transaction pooling (`:25061`).
  4. **Prometheus & Alertmanager:** Scrapes Droplet B local actuators and Droplet A's internal metrics proxy (`droplet-a:9100/metrics/<service>`) over WireGuard, dispatching incident alerts via Slack and Twilio.
  5. **Blast Radius Isolation:** Heavy admin aggregations and bulk moderation exports run on dedicated compute and cannot starve consumer/creator workloads on Droplet A.

---

### 3.3 Managed Data & Storage Layer
* **DO Managed PostgreSQL 16 + Built-In PgBouncer Multiplexing:**
  * **Configuration:** 1 vCPU / 1 GB RAM dedicated database cluster (`22` usable backend connections) — **$15.00 / month**.
  * **Weighted PgBouncer Transaction Pooling (`:25061`):** Weighted transaction pools (`size=3` for hot DBs `auth`, `posts`, `feeds`, `podcasts`; `size=1` for `profiles`, `comments`, `media`, `financial`, `admin`, `unleash` = `18` max PG backends) allow microservices to run **8–10 HikariCP connections** (`&prepareThreshold=0`) without exhausting cluster connections, while **`SPRING_FLYWAY_URL`** pins startup schema migrations to direct PostgreSQL **`:25060`** (`4` remaining connection slots) for session-level advisory locks.
  * **Features:** Automated daily backups with point-in-time recovery (PITR), automated security patching, standby failover options, and TLS encryption (`?sslmode=require`).
  * **Multi-Tenancy:** Isolated databases per microservice (`harborline_auth`, `harborline_posts`, `harborline_podcasts`, `harborline_profiles`, etc.).
  * **Tiered Hybrid Transactional Outbox:** Domain events are appended to persistent host-mounted **Chronicle Queue L1 WAL** volumes (`outbox_*` mounted at `/var/log/harborline/outbox`) via `ChronicleOutboxPublisher`, drained gracefully on `SIGTERM` via `SmartLifecycle` (`ChronicleOutboxFlusher`), and paired with rolling-window Tier-0 reconciliation workers in `harborline-financial` and `harborline-auth`.
* **DO Spaces (S3 Object Storage) + Global CDN:**
  * **Configuration:** Base tier includes 250 GB storage + 1,000 GB (1 TB) outbound transfer — **$5.00 / month** ($0.01/GB overage).
  * **Workloads:** Podcast episode MP3s, iTunes cover artwork, creator video uploads, transcode outputs.
  * **Security:** Public assets served via CDN; private Media Library media restricted to pre-signed S3 URLs.

---

## 4. Comprehensive Security Architecture & Zero-Trust Control Plane

### 4.1 Cloudflare Web Application Firewall (WAF) Integration & Origin Shielding

Public traffic targeting the Harborline platform (`harborline.social`, `podcasts.harborline.social`, `api.harborline.social`) never establishes a direct TCP handshake with origin compute nodes. All ingress routes through Cloudflare's Anycast edge network, where multi-layered perimeter inspection is enforced:

1. **Managed WAF & OWASP Core Ruleset:**
   * **Payload Inspection:** Cloudflare Managed Rulesets and OWASP ModSecurity Core Rule Set (CRS) inspect HTTP/HTTPS request bodies, query strings, and headers at the edge.
   * **Threat Neutralization:** Common attack vectors including SQL Injection (SQLi), Cross-Site Scripting (XSS), Remote Code Execution (RCE), and Path Traversal (`../`) are dropped at Cloudflare's edge before ever reaching Droplet A.
   * **Volumetric DDoS Mitigation:** Layer 3/4 SYN floods and Layer 7 HTTP flood attacks are absorbed by Cloudflare's Anycast network capacity (300+ Tbps).
2. **Origin Direct-IP Shielding (Preventing WAF Bypass):**
   * A critical vulnerability in cloud deployments is attackers scanning public IPv4 blocks (e.g. via Shodan or Censys) to discover the origin server's direct IP address and bypass edge WAF protections.
   * **DigitalOcean Cloud Firewall Enforcement:** Inbound TCP ports `80` and `443` on Droplet A are strictly firewalled at the DigitalOcean hypervisor layer to accept connections **exclusively from published Cloudflare IP prefixes** (such as `173.245.48.0/20`, `103.21.244.0/22`, `104.16.0.0/13`, `2400:cb00::/32`, etc.).
   * **Direct Attack Dropping:** Any external request sent directly to Droplet A's public IP address (`http://159.x.y.z`) is dropped immediately by the cloud firewall without allocating CPU cycles or reaching OpenResty (`harborline-gateway`).
3. **Authenticated Origin Pulls & TLS Strict:**
   * In addition to IP whitelisting, Cloudflare Authenticated Origin Pulls use mutual TLS (mTLS) with Cloudflare client certificates validated by OpenResty.
   * SSL is set to **Full (Strict)**, requiring valid TLS certificates across both edge-to-client and edge-to-origin legs.
4. **Real Client IP Restoration (`CF-Connecting-IP`):**
   * Because incoming packets originate from Cloudflare edge proxy IPs, OpenResty is configured with `set_real_ip_from` directives pointing to Cloudflare CIDR blocks and `real_ip_header CF-Connecting-IP`.
   * Downstream microservices, the API BFF, and analytics telemetry receive the authentic end-user IP address for abuse prevention, view-count geo-tagging, and localized rate limiting.

---

### 4.2 Administrative Access Architecture (Zero Inbound Exposure via Tailscale)

Administrative workflows, financial operations, and content moderation are completely air-gapped from the public platform on **Droplet B**. The host maintains **zero exposure to the open internet**:

1. **Total Public Ingress Blockade:**
   * DigitalOcean Cloud Firewall enforces a blanket **`DROP 0.0.0.0/0` on all inbound ports** (including SSH port `22`, HTTP `80`, and HTTPS `443`).
   * Automated port scanners and botnets discover Droplet B as completely dead, non-existent address space.
2. **Outbound-Only Ingress via Tailscale WireGuard Mesh:**
   * **The Outbound Handshake:** On boot, the `tailscaled` daemon on Droplet B initiates an **outbound-only** connection to Tailscale's coordination servers over HTTPS (port 443) and UDP. Because the connection originates from *inside* the droplet, the DO firewall allows it.
   * **Virtual Network Interface (`tailscale0`):** Tailscale provisions a private virtual network adapter inside the Linux kernel on Droplet B, assigning it a private CGNAT IP address (`100.x.y.z`) and MagicDNS hostname (e.g., `admin-node.harborline.ts.net`).
   * **NAT Hole Punching & Encrypted Relays:** Tailscale uses UDP NAT hole punching to establish direct, peer-to-peer WireGuard tunnels between the administrator's laptop and Droplet B. If direct UDP is blocked by a restrictive local network, it automatically falls back to encrypted DERP relays over outbound HTTPS, maintaining 100% connectivity without opening any inbound ports on the droplet.
3. **Admin Web Dashboard Access (`harborline-admin-ui`):**
   * Staff connect their workstation to the private Tailnet.
   * Staff open `http://100.x.y.z:3000` (or `http://admin-node:3000`) in their browser.
   * Traffic is encrypted end-to-end via WireGuard and flows directly into the `harborline-admin-ui` container. No public DNS record exists for the admin interface.
4. **Terminal / Console Access (Tailscale SSH):**
   * Standard SSH port 22 is **NOT** exposed to the internet.
   * Platform engineers use **Tailscale SSH** (`ssh admin@admin-node`). Tailscale intercepts the session, validates user identity via corporate SSO (Google Workspace or GitHub) + hardware 2FA (WebAuthn / FIDO2 security key), and grants access without managing static SSH private/public keys.
5. **Private VPC Back-Office Isolation (`10.106.0.0/16`):**
   * `harborline-admin-api` communicates with backend services on Droplet A across the private, unmetered DigitalOcean VPC using internal gRPC and shared edge secrets (`X-Gateway-Secret`).
   * **Blast Radius Containment:** Heavy administrative batch jobs (such as ClickHouse historical analytics queries, DMCA media purges, or bulk accounting reconciliations) consume CPU and memory strictly on Droplet B, ensuring that user-facing streaming and post ingestion on Droplet A remain completely unaffected.
6. **Economics & Vendor Independence:**
   * **$0.00 / month:** Tailscale's permanent free tier covers up to 3 admin users and 100 connected devices at zero cost.
   * **Self-Hosted Headscale Fallback:** Because Tailscale uses standard WireGuard, the entire mesh can transition to the 100% open-source, self-hosted **Headscale** coordination server at any time with zero client software changes.

---

### 4.3 DigitalOcean Cloud Firewall & Security Matrix

| Node / Target | Direction | Protocol & Port | Allowed Sources | Purpose & Enforcement |
|---|---|---|---|---|
| **Droplet A** (Public Node) | Inbound | TCP 80, 443 | Cloudflare IP Ranges Only | Public web, API, and RSS traffic; drops direct-IP scanners |
| **Droplet A** (Public Node) | Inbound | All internal ports | Droplet B (`10.106.0.0/16`) | Internal VPC communication for admin gRPC and analytics |
| **Droplet A** (Public Node) | Outbound | All traffic | `0.0.0.0/0` | Upstream APIs, Spaces syncing, package security updates |
| **Droplet B** (Admin Node) | Inbound | **ALL PORTS** | **BLOCKED (`DROP 0.0.0.0/0`)** | Air-gapped control plane; zero public ports exposed |
| **Droplet B** (Admin Node) | Inbound | Internal VPC | Droplet A (`10.106.0.0/16`) | Private VPC internal cluster communication |
| **Droplet B** (Admin Node) | Outbound | UDP 41641 / TCP 443 | Tailscale Coordination & DERP | Outbound-only WireGuard mesh registration and tunnels |
| **Droplet B** (Admin Node) | Outbound | All internal ports | Droplet A (`10.106.0.0/16`) | VPC gRPC queries to backend services and ClickHouse |
| **DO Managed PostgreSQL 16** | Inbound | TCP 5432 | Droplet A & B VPC IPs | Managed Trusted Sources; rejects all public internet IPs |
| **DO Spaces S3 Object Storage**| Inbound | HTTPS 443 | Cloudflare CDN & Pre-signed URLs | Media delivery CDN and creator audio/video uploads |

> [!NOTE]
> For application-level distributed tracing, request correlation, and MDC header propagation rules across microservices, refer to the dedicated specification in [`docs/architecture/request_id_distributed_tracing_plan.md`](../architecture/request_id_distributed_tracing_plan.md).

---

## 5. Bandwidth, Storage & Egress Budgeting

### 5.1 Egress Allowance vs. Overage Rates
* **Droplet Pool:** Droplet A (5 TB) + Droplet B (4 TB) = **9,000 GB (9 TB) pooled transfer/month** included free.
* **Internal DO VPC:** 100% free and unmetered ($0.00/GB) between all nodes and managed databases.
* **DO Spaces CDN:** 1,000 GB (1 TB) included in base $5/mo plan; **$0.01 per GB ($10 per TB)** for overage (8–10× cheaper than AWS CloudFront at $0.085/GB).
* **Cloudflare Edge CDN:** Free unmetered caching for static web assets.

### 5.2 Podcast Audio Streaming Math (Strategy B Live Chunked MP3)
* Average episode size: **~42 MB** (45-minute episode @ 128 kbps stereo MP3).
* Base allowance (1,000 GB): Covers **~23,800 full episode listens/downloads per month for $0.00 additional egress**.

| Monthly Episode Listens | Total Egress | Included Transfer | Billable Overage | Additional Egress | Total Spaces Bill |
|---|---|---|---|---|---|
| **1,000 listens** | 42 GB | 1,000 GB | 0 GB | **$0.00** | $5.00 / mo |
| **10,000 listens** | 420 GB | 1,000 GB | 0 GB | **$0.00** | $5.00 / mo |
| **23,800 listens** *(Baseline limit)* | 1,000 GB (1.0 TB) | 1,000 GB | 0 GB | **$0.00** | $5.00 / mo |
| **50,000 listens** | 2,100 GB (2.1 TB) | 1,000 GB | 1,100 GB | **$11.00** | $16.00 / mo |
| **100,000 listens** | 4,200 GB (4.2 TB) | 1,000 GB | 3,200 GB | **$32.00** | $37.00 / mo |
| **250,000 listens** | 10,500 GB (10.5 TB)| 1,000 GB | 9,500 GB | **$95.00** | $100.00 / mo |
| **500,000 listens** | 21,000 GB (21.0 TB)| 1,000 GB | 20,000 GB | **$200.00** | $205.00 / mo |

* **Egress vs. Revenue Unit Economics:** At 100,000 listens/mo, gross audio ad revenue ($20 CPM) generates **$2,000.00/mo** ($900 platform cut / $1,100 creator share). The $32 egress cost represents only **1.6%** of gross ad revenue.

---

## 6. Financial Summary & Break-Even Matrix

### 6.1 Monthly Infrastructure Cost Breakdown

| Resource | Configuration | Monthly Cost |
|---|---|---|
| **Droplet A (Platform Node)** | 4 vCPU / 8 GB RAM (`s-4vcpu-8gb`) | **$48.00** |
| **Droplet B (Air-Gapped Admin Node)**| 2 vCPU / 4 GB RAM (`s-2vcpu-4gb`) | **$24.00** |
| **DO Managed PostgreSQL 16** | 1 vCPU / 1 GB RAM Dedicated Cluster | **$15.00** |
| **DO Spaces S3 + CDN** | 250 GB Storage + 1,000 GB Transfer Base Plan (`harborline-media-prod` + `harborline-logs-prod`) | **$5.00** |
| **Data Egress (<24,000 listens)** | Fully covered by base quotas | **$0.00** |
| **DigitalOcean Private VPC** | 10 Gbps Private Subnet (`10.106.0.0/16`) | **$0.00** |
| **Cloudflare Edge CDN & WAF** | Free Plan (DDoS shield, SSL, edge caching) | **$0.00** |
| **Tailscale Zero-Trust Mesh** | Free Tier (Up to 3 users + 100 devices) | **$0.00** |
| **Staging Environment (Ephemeral)** | Golden Snapshot storage (~10–20 GB @ $0.06/GB/mo) + on-demand run | **~$0.60 – $1.20 / month** |
| **Total Monthly Infrastructure Cost** | | **~$92.60 – $93.20 / month** |

*(Single-Droplet Phase 0 alternative without separate admin node: **$68.60 / month**).*

---

### 6.2 Subscription Break-Even Requirements

Accounting for Stripe payment processing fees (2.9% + $0.30 per transaction):

| Subscription Tier | Retail Price | Net Revenue After Stripe | Paying Subscribers Needed for Break-Even ($93/mo) |
|---|---|---|---|
| **`Creator Pro`** *(Podcasters / Creators)* | **$14.99 / mo** | **$14.26 / mo** | **7 subscribers** ($99.82 net) |
| **`Harborline+`** *(Ad-Free Listeners)* | **$4.99 / mo** | **$4.55 / mo** | **21 subscribers** ($95.55 net) |
| **Mixed Model** | Both tiers | Blended | **4 Creator Pro + 8 Harborline+ = 12 subscribers** ($93.44 net) |

---

### 6.3 Staging Strategy: Ephemeral Snapshot & Destroy Economics

DigitalOcean bills the full hourly/monthly rate for powered-off Droplets ($48/mo) because virtual CPU, RAM, and SSD storage remain reserved.
To eliminate non-production compute waste while maintaining strict 1:1 production parity:
- **Inactive State:** The Staging Droplet is **destroyed** when not in active use. Its state, Docker images, and configurations are preserved in an immutable DigitalOcean Block Snapshot (`harborline-staging-golden-vX`) costing **$0.06/GB/mo (~$0.60–$1.20/mo)**.
- **Active Testing State:** When pre-production validation is required, a Droplet is created from the snapshot in **< 2 minutes** at **$0.071/hr** (`s-4vcpu-8gb`) or **$0.036/hr** (`s-2vcpu-4gb`).
- **Post-Test Teardown:** Once [`scripts/smoke-test-phase0.sh`](../../scripts/smoke-test-phase0.sh) passes and changes are promoted to production, the staging Droplet is destroyed, immediately stopping compute billing. Full operational procedures are detailed in the [Ephemeral Staging Environment Runbook](../operations/ephemeral_staging_runbook.md).

---

## 7. Phased Infrastructure Scaling Roadmap

```mermaid
flowchart LR
    Phase1["Phase 1: Launch & Validation ($80-$92/mo, 0-1,000 Users)<br/>Single Droplet Compose (Lean MVP)"]
    Phase2["Phase 2: Creator Growth ($150-$320/mo, 1,000-50,000 Users)<br/>Multi-Node Docker Swarm Cluster"]
    Phase3["Phase 3 & 4: Hyper-Scale Kubernetes ($450-$1,200/mo, 50,000+ Users)<br/>DigitalOcean Kubernetes (DOKS)"]

    Phase1 -->|Docker Swarm Transition| Phase2
    Phase2 -->|Kubernetes Migration| Phase3
```

1. **Phase 1: Launch & Validation (Months 1–3, 0–1,000 Users) — ~$80–$92 / mo:**
   * Launch Dual-Droplet VPC Docker Compose setup (Droplet A Public Platform + Droplet B Air-Gapped Admin).
   * Verify open RSS syndication across Apple Podcasts, Spotify, and Amazon Music.
   * Maintain real-time container health and system telemetry.
2. **Phase 2: Creator Growth & Docker Swarm Cluster (Months 4–8, 1,000–50,000 Users) — ~$150–$320 / mo:**
   * **Docker Swarm Clustering Transition:** Transition from single-node Docker Compose to a multi-node **Docker Swarm cluster** (1 Manager Droplet + 1–2 Worker Droplets) in `harborline-vpc-nyc3`.
   * **Zero-Downtime Rolling Updates:** Enables native `order: start-first` rolling updates, automated container self-healing, and Raft-encrypted secrets across multiple Droplets without the memory overhead or operational complexity of Kubernetes.
   * **100% Compose Reuse:** Microservices reuse existing Docker images and Compose definitions via `docker stack deploy`, scaling stateless services (`replicas: 2+`) while pinning stateful local stores (ClickHouse, Apache Kvrocks) to the primary node via placement constraints.
   * **Data & Feature Scale:** Upgrade Managed Postgres to 4 GB RAM ($60/mo). Introduce [`harborline-financial`](../../harborline-financial) (Stripe Connect Express payouts) and [`harborline-commerce`](../../harborline-commerce).
3. **Phase 3 & 4: Hyper-Scale Kubernetes (Months 9+, 50,000–1,000,000+ Users) — ~$450–$1,200 / mo:**
   * Zero-downtime migration from Docker Swarm to **DigitalOcean Kubernetes (DOKS)**.
   * Dynamic horizontal pod auto-scaling (HPA) for Java microservices based on CPU/memory pressure.
   * Standby HA failover replica for PostgreSQL and dedicated ClickHouse cluster nodes.

---

## 8. Operational Verification & Execution Overview

Operational verification is split into local development testing and production deployment execution:

- **Local Verification:** Environment bootstrap (`setup-workspace.sh`), container mesh bringup (`droplet-phase0/docker-compose.local.yml`), and automated 57-check end-to-end smoke testing (`smoke-test-phase0.sh`).
- **Production Rollout:** VPC provisioning, Droplet A & Droplet B deployment, Cloudflare-only UFW rules, and Managed DB & Spaces setup.

> [!NOTE]
> Detailed command-line execution instructions and test workflows are maintained in the dedicated **[`operational_verification_runbook.md`](../operations/operational_verification_runbook.md)** and **[`production_cloud_provisioning_runbook.md`](../operations/production_cloud_provisioning_runbook.md)**.
