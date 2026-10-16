# Master Incident Alerting & Notification Strategy Plan

> **Classification:** Operations, Platform Reliability, and Threat Response  
> **Master Reference:** [`docs/operations/pre_launch_checklist.md`](file:///home/ben/Projects/alldare/docs/operations/pre_launch_checklist.md), [`docs/infrastructure/master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md), & [`AGENTS.md`](file:///home/ben/Projects/alldare/AGENTS.md)  
> **Status:** Draft / Planned for Review  

---

## 1. Executive Summary & Design Principles

This document establishes the architecture and implementation strategy for **Security Incident & Platform Reliability Alerting** on the Alldare Platform.

### Core Constraints & Context
1. **Zero New Chat App Overhead:** The operational team does not use Slack or Discord. Monitoring notifications must integrate directly into existing daily habits (native Email inbox and native mobile phone SMS).
2. **Zero SaaS Seat Fees (Phase 0 Budget Alignment):** Commercial incident platforms (PagerDuty at $21–$41/user/mo, Opsgenie, or team SMS distribution lists) add unnecessary recurring fixed overhead during early Phase 0 ($80/mo break-even budget target).
3. **Existing Platform Synergy:** The platform already has production-tested **Twilio** and **Plivo** gateways integrated (`alldare-auth`), plus the local telephony test harness ([`alldare-sms-mock`](file:///home/ben/Projects/alldare/alldare-sms-mock)). Alerting leverages this existing foundation to dispatch emergency SMS alerts at fractional carrier cost (~$0.0079 per text).
4. **Alert Fatigue Prevention:** Clear separation of urgency ensures engineers are never woke up for non-critical warnings, while ensuring Sev-1 outages trigger immediate phone wake-up alerts.

---

## 2. Two-Tier Alert Classification Matrix

Alerts are bifurcated into two distinct operational severity classes:

```mermaid
flowchart TD
    subgraph SignalIngestion ["Telemetry & Signal Sources"]
        GW["OpenResty Gateway (HTTP Status & Edge WAF)"]
        JVM["Spring Boot Services (/actuator/prometheus)"]
        DOCKER["Docker Engine (Restart Counts & OOM Kills)"]
        STORES["PostgreSQL, Valkey & ClickHouse Health"]
    end

    subgraph Evaluation ["Evaluation & Routing Engine"]
        PROM["Prometheus Rule Engine"]
        AM["Alertmanager Routing Tree"]
    end

    subgraph NotificationTiers ["Notification Delivery Channels"]
        T1["Tier 1: Direct Email (Warnings / Informational)\n• Non-disruptive, asynchronous review\n• Filterable in mail client"]
        T2["Tier 2: Direct SMS via Twilio (Critical Sev-1 Outages)\n• Emergency phone wake-up / immediate action\n• Fanned out in parallel to all on-call numbers"]
    end

    GW --> PROM
    JVM --> PROM
    DOCKER --> PROM
    STORES --> PROM

    PROM -->|"Active Alert"| AM
    AM -->|"severity == warning"| T1
    AM -->|"severity == critical"| T1
    AM -->|"severity == critical"| T2
```

### Detailed Routing Specifications

| Alert Identifier | Metric Condition | Duration | Severity | Route | Description & Operator Action |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`InboundHeaderSpoofSpike`** | `sum(rate(nginx_security_spoof_attempts_total[1m])) > 10` | 1m | `warning` | **Email** | Malicious client actively probing internal identity headers (`X-User-Id`). Check IP logs; verify fail-closed sanitization. |
| **`FailedLoginSpike`** | `sum(rate(auth_login_failures_total[1m])) > 50` | 2m | `warning` | **Email** | Abnormal spike in failed credential/OTP attempts. Potential brute-force attack; verify edge rate limits are engaging. |
| **`HostMemoryHigh`** | `(1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)) * 100 > 85` | 5m | `warning` | **Email** | Host RAM utilization $> 85\%$. Plan cache eviction or Droplet resize before OOM event occurs. |
| **`HostDiskSpaceHigh`** | `(1 - (node_filesystem_avail_bytes / node_filesystem_size_bytes)) * 100 > 85` | 10m | `warning` | **Email** | Storage utilization $> 85\%$. Prune unused Docker layers or rotate archived logs. |
| **`Http5xxErrorRateHigh`** | `(sum(rate(nginx_http_requests_total{status=~"5.."}[2m])) / sum(rate(nginx_http_requests_total[2m]))) * 100 > 1` | 2m | **`critical`** | **Email + SMS** | **Sev-1:** Platform-wide HTTP 5xx error rate exceeds 1%. Customer-facing degradation; immediate intervention required. |
| **`EdgeGatewayOutage`** | `probe_success{job="blackbox_gateway"} == 0` | 30s | **`critical`** | **Email + SMS** | **Sev-1:** Public edge proxy (`https://alldare.online/health`) unreachable. Ingress down. |
| **`ContainerRestartLoop`** | `increase(container_restart_count[5m]) >= 2` | 1m | **`critical`** | **Email + SMS** | **Sev-1:** Microservice container repeatedly crashing or killed by Linux OOM killer. |
| **`DatabasePoolExhausted`** | `hikaricp_connections_pending > 0` | 1m | **`critical`** | **Email + SMS** | **Sev-1:** Connection pool starved; database queries blocked across microservice cluster. |

---

## 3. Broadcast Fan-Out Architecture (SMS Distribution)

When a critical outage occurs, the system must support dispatching the alert to one or multiple recipients simultaneously without requiring a third-party SMS group chat SaaS.

```mermaid
flowchart LR
    AM["Alertmanager\n(Single Webhook Call)"] --> RELAY["alldare-alert-twilio\n(Webhook Relay Container)"]
    
    subgraph FanOut ["Parallel Carrier Fan-Out"]
        RELAY -->|"POST /Messages.json"| TW1["Twilio API -> Primary Phone (+1555...)"]
        RELAY -->|"POST /Messages.json"| TW2["Twilio API -> Backup Phone (+1555...)"]
        RELAY -->|"POST /Messages.json"| TW3["Twilio API -> Ops Secondary (+1555...)"]
    end
```

### Fan-Out Mechanism
1. Alertmanager makes **one** internal HTTP POST request to the local forwarder: `http://alert-twilio:8096/alert`.
2. The forwarder parses the payload, renders a concise 140-character SMS text (e.g. `[CRITICAL] Alldare Outage: HTTP 5xx rate > 1% (current: 2.8%). Check gateway & auth logs immediately.`), and reads the comma-separated target list:
   ```env
   ALERT_PHONE_TO=+15551110001,+15551110002
   ```
3. The forwarder dispatches parallel asynchronous calls to Twilio's REST API (`POST /2010-04-01/Accounts/{AccountSid}/Messages.json`).
4. Every team member receives the SMS alert within seconds on their native handset messaging app.

---

## 4. Component Topology & Deployment Nodes

Following the platform's **Dual-Droplet Private VPC Topology** ([`admin_droplet_infrastructure_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/admin_droplet_infrastructure_design.md)), monitoring components are isolated to prevent monitoring failure during platform overload:

### Droplet B (Air-Gapped Operations Node)
* **Prometheus:** Scrapes Droplet A metrics across the private VPC network (`10.106.0.0/16`). If Droplet A experiences high CPU or memory thrashing, Droplet B continues monitoring unaffected.
* **Alertmanager:** Evaluates rules, dedupes alerts, and enforces suppression/inhibition logic.
* **`alert-twilio` (Relay Container):** Lightweight Python/FastAPI forwarder (~25MB RAM) that accepts Alertmanager webhooks and triggers Twilio API calls.
* **Grafana:** Dashboards and historical visual reporting, accessible exclusively via the Tailscale WireGuard mesh (`tailscale0`).

### Droplet A (Core Public Platform Node)
* Exposes standard `/actuator/prometheus` endpoints on core microservices.
* Runs OpenResty Prometheus exporter (`nginx-lua-prometheus`) on edge ingress.
* Exposes cAdvisor/NodeExporter metrics for container CPU, memory, and restart counts.

---

## 5. Noise Suppression & Inhibition Rules

To prevent cascading alert storms (e.g. receiving 40 individual microservice failure texts when the edge gateway reboots), Alertmanager enforces **Inhibition Rules**:

```yaml
inhibit_rules:
  # If EdgeGatewayOutage is firing, mute all downstream 5xx and latency alerts
  - source_match:
      alertname: 'EdgeGatewayOutage'
    target_match_re:
      alertname: 'Http5xxErrorRateHigh|ServiceDown'
    equal: ['environment']

  # If DatabasePoolExhausted is firing, mute dependent read/write timeout alerts
  - source_match:
      alertname: 'DatabasePoolExhausted'
    target_match_re:
      alertname: 'Http5xxErrorRateHigh'
    equal: ['environment']
```

---

## 6. Implementation Checklist & Verification

When executing this plan:

- [ ] **Phase 1: Local Verification Harness**
  - Add Prometheus, Alertmanager, and `alert-twilio` to [`alldare-infrastructure/local-infrastructure/docker-compose.yml`](file:///home/ben/Projects/alldare/alldare-infrastructure/local-infrastructure/docker-compose.yml).
  - Point `alert-twilio`'s Twilio endpoint to [`alldare-sms-mock:8095`](file:///home/ben/Projects/alldare/alldare-sms-mock) to test SMS fan-out locally with zero carrier costs.
  - Trigger simulated 5xx errors and container restart failures to verify end-to-end receipt in mock logs.
- [ ] **Phase 2: SMTP Email Delivery Configuration**
  - Provision production SMTP credentials (e.g., Amazon SES, Postmark, SendGrid, or Google Workspace SMTP relay).
  - Verify TLS handshake and delivery to `ALERT_EMAIL_TO`.
- [ ] **Phase 3: Production Deployment to Droplet B**
  - Integrate Prometheus and Alertmanager into [`alldare-infrastructure/droplet-b-admin/docker-compose.prod.yml`](file:///home/ben/Projects/alldare/alldare-infrastructure/droplet-b-admin/docker-compose.prod.yml).
  - Verify VPC private network scrape endpoints between Droplet B and Droplet A.
  - Update [`docs/operations/pre_launch_checklist.md`](file:///home/ben/Projects/alldare/docs/operations/pre_launch_checklist.md) item 5 to verified.

---

## 7. Open Architectural Decisions for Review

1. **SMTP Provider Selection:** Choose preferred transactional SMTP provider (Amazon SES at $0.10/1000 emails, Postmark, SendGrid, or existing domain mail server).
2. **On-Call Schedule vs Broadcast:** Confirm whether all critical alerts should always broadcast to all registered phone numbers simultaneously, or if a calendar rotation is desired in the future.
3. **SMS Monthly Safety Ceiling:** Configure an account spend limit on Twilio ($5.00/mo cap) to prevent accidental carrier charges if a broken alert rule loops.
