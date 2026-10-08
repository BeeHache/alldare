# Isolated Admin Droplet & Control Plane — Infrastructure Design Document

> **Target Architecture:** Dual-Droplet Private Network Segmentation (DigitalOcean VPC)  
> **Classification:** Trust & Safety, Operations, and Infrastructure Security  
> **Security Baseline:** Zero-Trust Access via Tailscale WireGuard Mesh (`tailscale0`)  
> **Master Reference:** [`docs/infrastructure/deployment_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/deployment_design.md), [`docs/infrastructure/master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md), & [`AGENTS.md`](file:///home/ben/Projects/alldare/AGENTS.md)

---

## 1. Executive Summary & Design Rationale

Exposing staff administrative tools on public internet domains (`alldare.online/admin` or `publisher.alldare.online/admin`) creates significant security, operational, and performance risks. 

Isolating administrative pages and back-office services onto a **dedicated, separate DigitalOcean Droplet** establishes a hardened, air-gapped administrative perimeter:

1. **Zero Attack Surface (Invisible to Shodan / Scanners):**
   * The Admin Droplet has **no open public HTTP/HTTPS ports (80/443)** and **no open public SSH port (22)** exposed to the public internet.
   * Access is routed exclusively through a private **Tailscale WireGuard Mesh** (`tailscale0`). The DO Cloud Firewall drops all inbound public traffic (`DROP 0.0.0.0/0`).
2. **Resource Isolation & Zero Blast Radius:**
   * Administrative batch operations (heavy ClickHouse aggregations, audit log searches, transcoding queue inspections) run on dedicated compute and can never starve public services or cause JVM OOM kills on consumer/creator workloads.
3. **Clean Codebase Separation:**
   * Public client bundles ([`alldare-publisher`](file:///home/ben/Projects/alldare/alldare-publisher) and [`alldare-web`](file:///home/ben/Projects/alldare/alldare-web)) contain **zero** administrative routes, staff schemas, or moderation logic in their compiled JavaScript.
4. **Regulatory & Audit Compliance:**
   * Aligns with **SOC 2 Type II**, **ISO 27001**, and **FTC compliance** requirements for strict network segmentation between public multi-tenant workloads and administrative control planes.

---

## 2. Infrastructure & Network Topology

```mermaid
flowchart TB
    subgraph PublicInternet["Open Internet (Public DNS / IPv4)"]
        CLIENT["Creators and Listeners (Web, Mobile, RSS Readers)"]
        ATTACKER["Bots, Crawlers, and Port Scanners"]
    end

    subgraph CloudflareEdge["Cloudflare Edge Security"]
        CF_PUB["Public CDN and WAF (alldare.online / podcasts.alldare.online)"]
    end

    subgraph TailscaleMesh["Tailscale Encrypted WireGuard Overlay (Private CGNAT 100.x.y.z)"]
        TS_CTRL["Tailscale Coordination Plane (Key Exchange and ACLs)"]
    end

    subgraph DO_VPC["DigitalOcean Private VPC (10.106.0.0/16 Free Internal 10Gbps Subnet)"]
        subgraph Droplet1["Droplet A: Public Ingress and Platform Node (4 vCPU / 8 GB RAM)"]
            GW["OpenResty Gateway (Ports 80 and 443)"]
            PUB["alldare-publisher (Angular Studio SPA Port 4200)"]
            WEB["alldare-web (Angular Social SPA Port 4200)"]
            API["alldare-api (REST to gRPC BFF Router Port 8080)"]
            CORE["Core Java Services (auth, podcasts, posts, media, profiles)"]
            CH["ClickHouse OLAP (Ports 8123 and 9000)"]
            MSG_VK["Apache Kvrocks (Port 6379) and Valkey (Port 6380)"]
        end

        subgraph Droplet2["Droplet B: Staff Admin and Operations Node (1-2 vCPU / 2-4 GB RAM)"]
            TS_DAEMON["tailscaled (Outbound WireGuard to Tailnet)"]
            ADMIN_UI["alldare-admin-ui (Dedicated Staff SPA Port 3000)"]
            ADMIN_BFF["alldare-admin-api (Staff Operations Service Port 8095)"]
        end

        subgraph ManagedData["Managed Cloud Data Layer"]
            DO_PG["DO Managed PostgreSQL 16 (Trusted Sources: Droplet A and Droplet B)"]
            DO_SPACES["DO Spaces S3 Storage and CDN"]
        end
    end

    CLIENT --> CF_PUB
    CF_PUB --> GW
    ATTACKER -.->|Blocked by Cloudflare WAF| Droplet1
    ATTACKER -.->|Dropped by Cloud Firewall (0.0.0.0/0 Blocked)| Droplet2

    GW --> PUB
    GW --> WEB
    GW --> API
    API --> CORE
    CORE --> DO_PG
    CORE --> MSG_VK
    CORE --> CH
    CORE --> DO_SPACES

    STAFF["Platform Engineers and Staff"] --> TS_CTRL
    TS_CTRL --> TS_DAEMON
    TS_DAEMON --> ADMIN_UI
    TS_DAEMON --> ADMIN_BFF

    ADMIN_BFF -->|Private VPC gRPC| CORE
    ADMIN_BFF -->|Private VPC SQL| CH
    ADMIN_BFF -->|Private VPC SQL| DO_PG
```

---

## 3. Component Breakdown

### Droplet A: Public Edge & Platform Node
* **Compute:** 1× High-Performance Droplet (4 vCPU / 8 GB RAM) — **$48.00 / mo**
* **Public Ports:** `80`, `443` (Protected by Cloudflare WAF + OpenResty rate limiting).
* **Role:** Serves consumer traffic, creator studio (`alldare-publisher`), RSS/Atom feeds, video/audio transcoding, and social feeds.
* **Admin Footprint:** **Zero.** No `/admin` route or staff bundle deployed.

---

### Droplet B: Staff Admin & Operations Node
* **Compute:** 1× Basic Droplet (1–2 vCPU / 2–4 GB RAM) — **$12.00 – $24.00 / mo**
* **Public Ports:** **NONE.** DigitalOcean Cloud Firewall drops all inbound public IPv4/IPv6 traffic (`DROP 0.0.0.0/0`).
* **Ingress Mechanism (Zero-Trust via Tailscale):**
  * **Outbound Handshake:** Droplet B runs the `tailscaled` daemon, which initiates an **outbound-only** connection to Tailscale's coordination servers over HTTPS (port 443) and UDP. Because the connection originates from *inside* the droplet, the DO firewall permits it.
  * **Virtual Network Adapter (`tailscale0`):** Tailscale assigns Droplet B a private CGNAT IP address (e.g., `100.64.0.5`) and MagicDNS hostname (e.g., `admin-node.alldare.ts.net`).
  * **Admin Web Access:** Staff members run Tailscale on their workstations, authenticate via corporate SSO (Google Workspace or GitHub) + hardware MFA (FIDO2 / WebAuthn), and open `http://100.64.0.5:3000` (or `http://admin-node:3000`).
  * **Terminal / Shell Access (Tailscale SSH):** Port 22 is completely closed to the internet. Staff use Tailscale SSH (`ssh admin@admin-node`) with short-lived session authorization, eliminating static SSH key management.
  * **Cost & Lock-in Protection:** Stays within Tailscale's permanent free tier for small teams (up to 3 users and 100 devices at **$0.00/month**). Furthermore, Tailscale uses standard WireGuard; if you ever wish to self-host the control plane, the open-source **Headscale** server is a drop-in replacement with zero client reconfiguration.
* **Software Stack on Droplet B:**
  1. `alldare-admin-ui`: Standalone Angular SPA dedicated solely to staff workflows (Platform Pulse, Master Shows Catalog, XML Validator, User Triage, Transcoder Worker Queue, DMCA Review).
  2. `alldare-admin-api`: Administrative orchestration service communicating across the DO VPC with Droplet A's internal microservices via gRPC and ClickHouse JDBC.

---

## 4. Cost Analysis: Single Droplet vs. Dual-Droplet Architecture

| Resource | Single Droplet (Option C Original) | Dual-Droplet Isolated Admin Architecture |
| :--- | :--- | :--- |
| **Public Platform Node (Droplet A)** | 4 vCPU / 8 GB ($48.00/mo) | 4 vCPU / 8 GB ($48.00/mo) |
| **Admin Operations Node (Droplet B)**| $0.00 (Co-located on Droplet A) | 1–2 vCPU / 2–4 GB (**$12.00 – $24.00/mo**) |
| **DO VPC Private Network** | N/A | **$0.00** (Free, unlimited 10Gbps private bandwidth) |
| **DO Managed PostgreSQL 16** | 1 vCPU / 1 GB ($15.00/mo) | 1 vCPU / 1 GB ($15.00/mo) |
| **DO Spaces S3 + CDN (250GB)** | $5.00 / mo | $5.00 / mo |
| **Tailscale Zero-Trust Mesh** | N/A | **$0.00** (Free tier up to 3 users & 100 devices) |
| **Total Monthly Infrastructure** | **~$68.00 / month** | **~$80.00 – $92.00 / month** |

> [!TIP]
> For an additional **~$12 to $24/month**, the platform achieves enterprise-grade zero-trust isolation, air-gaps all administrative controls from the public internet, and eliminates the risk of public downtime caused by heavy administrative operations.

---

## 5. Implementation Roadmap & Milestones

```mermaid
flowchart TD
    subgraph P1["Phase 1: Network and Security Architecture"]
        A1["1. Provision DigitalOcean VPC (10.106.0.0/16)"] --> A2["2. Configure Cloud Firewall Rules (Drop 0.0.0.0/0 on Droplet B)"]
        A2 --> A3["3. Deploy Tailscale Daemon and Authenticate Node"]
    end

    subgraph P2["Phase 2: Dedicated Admin Repository and UI"]
        B1["4. Scaffold alldare-admin-ui (Standalone Angular SPA)"] --> B2["5. Build Super-Admin Command Components"]
        B2 --> B3["6. Configure Tailscale SSH and ACL Access Policies"]
    end

    subgraph P3["Phase 3: VPC Cross-Node Communication"]
        C1["7. Configure Private VPC gRPC Routes to Droplet A"] --> C2["8. Connect ClickHouse and Postgres Data Queries"]
        C2 --> C3["9. End-to-End Verification and Security Audit"]
    end

    P1 --> P2 --> P3
```

### Next Immediate Action:
1. Approve this architectural design.
2. Maintain [`alldare-publisher`](file:///home/ben/Projects/alldare/alldare-publisher) strictly as a creator studio (free of admin clutter).
3. Scaffold the isolated administrative stack ([`alldare-admin-ui`](file:///home/ben/Projects/alldare)) and define the DigitalOcean VPC / Tailscale daemon configuration in [`alldare-infrastructure`](file:///home/ben/Projects/alldare/alldare-infrastructure).
