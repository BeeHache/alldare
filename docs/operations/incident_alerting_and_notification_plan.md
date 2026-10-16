# Master Incident Alerting & Notification Strategy Plan

> **Classification:** Operations, Platform Reliability, and Threat Response  
> **Master Reference:** [`docs/operations/pre_launch_checklist.md`](file:///home/ben/Projects/alldare/docs/operations/pre_launch_checklist.md), [`docs/infrastructure/master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md), & [`AGENTS.md`](file:///home/ben/Projects/alldare/AGENTS.md)  
> **Status:** Draft / Planned for Review  

---

## 1. Executive Summary & Design Principles

This document establishes the architecture and implementation strategy for **Security Incident & Platform Reliability Alerting** on the Alldare Platform, using a hybrid combination of **Slack (ChatOps & Operational Visibility)** and **Direct SMS via Twilio (Emergency Sev-1 Wake-Up)**.

### Core Constraints & Context
1. **Industry-Standard ChatOps via Slack Free ($0/mo):** Uses a dedicated Slack workspace on the Free Plan. All alerts, deployments, and security telemetry feed into dedicated, organized channels with rich formatting, avoiding personal email inbox clutter.
2. **Zero SaaS Seat Fees (Phase 0 Budget Alignment):** Eliminates paid per-seat incident tools (PagerDuty at $21–$41/user/mo, Opsgenie, or paid Slack Pro seats). The Slack Free Plan and Twilio pay-as-you-go SMS preserve the platform's $80/mo break-even budget.
3. **Existing Platform Synergy:** Leverages existing production-tested **Twilio** credentials and client logic (`alldare-auth`), alongside the local telephony test harness ([`alldare-sms-mock`](file:///home/ben/Projects/alldare/alldare-sms-mock)).
4. **Alert Fatigue Prevention:** Clear separation of operational channels ensures daytime warnings are reviewed asynchronously in Slack, while catastrophic Sev-1 outages bypass chat mutes to ring/vibrate on-call mobile phones via SMS.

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
        T1["Tier 1: Slack Webhooks (ChatOps & Visibility)\n• Channel: #alerts-warnings\n• Formatted cards with metrics & links"]
        T2["Tier 2: Direct SMS via Twilio (Critical Sev-1 Outages)\n• Emergency phone wake-up / immediate action\n• Fanned out in parallel to all on-call numbers\n• Mirrored to Slack #alerts-critical"]
    end

    GW --> PROM
    JVM --> PROM
    DOCKER --> PROM
    STORES --> PROM

    PROM -->|"Active Alert"| AM
    AM -->|"severity == warning"| T1
    AM -->|"severity == critical"| T2
```

### Detailed Routing Specifications

| Alert Identifier | Metric Condition | Duration | Severity | Route | Description & Operator Action |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`InboundHeaderSpoofSpike`** | `sum(rate(nginx_security_spoof_attempts_total[1m])) > 10` | 1m | `warning` | **Slack (`#alerts-warnings`)** | Malicious client actively probing internal identity headers (`X-User-Id`). Check IP logs; verify fail-closed sanitization. |
| **`FailedLoginSpike`** | `sum(rate(auth_login_failures_total[1m])) > 50` | 2m | `warning` | **Slack (`#alerts-warnings`)** | Abnormal spike in failed credential/OTP attempts. Potential brute-force attack; verify edge rate limits are engaging. |
| **`HostMemoryHigh`** | `(1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)) * 100 > 85` | 5m | `warning` | **Slack (`#alerts-warnings`)** | Host RAM utilization $> 85\%$. Plan cache eviction or Droplet resize before OOM event occurs. |
| **`HostDiskSpaceHigh`** | `(1 - (node_filesystem_avail_bytes / node_filesystem_size_bytes)) * 100 > 85` | 10m | `warning` | **Slack (`#alerts-warnings`)** | Storage utilization $> 85\%$. Prune unused Docker layers or rotate archived logs. |
| **`Http5xxErrorRateHigh`** | `(sum(rate(nginx_http_requests_total{status=~"5.."}[2m])) / sum(rate(nginx_http_requests_total[2m]))) * 100 > 1` | 2m | **`critical`** | **Direct SMS + Slack (`#alerts-critical`)** | **Sev-1:** Platform-wide HTTP 5xx error rate exceeds 1%. Customer-facing degradation; immediate intervention required. |
| **`EdgeGatewayOutage`** | `probe_success{job="blackbox_gateway"} == 0` | 30s | **`critical`** | **Direct SMS + Slack (`#alerts-critical`)** | **Sev-1:** Public edge proxy (`https://alldare.online/health`) unreachable. Ingress down. |
| **`ContainerRestartLoop`** | `increase(container_restart_count[5m]) >= 2` | 1m | **`critical`** | **Direct SMS + Slack (`#alerts-critical`)** | **Sev-1:** Microservice container repeatedly crashing or killed by Linux OOM killer. |
| **`DatabasePoolExhausted`** | `hikaricp_connections_pending > 0` | 1m | **`critical`** | **Direct SMS + Slack (`#alerts-critical`)** | **Sev-1:** Connection pool starved; database queries blocked across microservice cluster. |

---

## 3. Broadcast Fan-Out Architecture (SMS Distribution)

When a critical outage occurs, Alertmanager triggers both the Slack incident channel and parallel carrier SMS dispatch:

```mermaid
flowchart LR
    AM["Alertmanager\n(Critical Trigger)"] --> SLACK["Slack Incoming Webhook\n(#alerts-critical)"]
    AM --> RELAY["alldare-alert-twilio\n(Webhook Relay Container)"]
    
    subgraph FanOut ["Parallel Carrier Fan-Out"]
        RELAY -->|"POST /Messages.json"| TW1["Twilio API -> Primary Phone (+1555...)"]
        RELAY -->|"POST /Messages.json"| TW2["Twilio API -> Backup Phone (+1555...)"]
        RELAY -->|"POST /Messages.json"| TW3["Twilio API -> Ops Secondary (+1555...)"]
    end
```

### Fan-Out Mechanism
1. Alertmanager makes an internal HTTP POST request to the local forwarder: `http://alert-twilio:8096/alert`.
2. The forwarder parses the payload, renders a concise 140-character SMS text (e.g. `[CRITICAL] Alldare Outage: HTTP 5xx rate > 1% (current: 2.8%). Check gateway & auth logs immediately.`), and reads the comma-separated target list:
   ```env
   ALERT_PHONE_TO=+15551110001,+15551110002
   ```
3. The forwarder dispatches parallel asynchronous calls to Twilio's REST API (`POST /2010-04-01/Accounts/{AccountSid}/Messages.json`).
4. Every on-call engineer receives the SMS alert within seconds on their native handset messaging app, while the Slack `#alerts-critical` channel captures the full diagnostic context for collaborative triage.

---

## 4. Alertmanager Routing & Slack Channel Topology

Alertmanager natively supports Slack incoming webhooks through its built-in `slack_configs` block.

### Alertmanager Configuration (`alldare-infrastructure/monitoring/alertmanager.yml`)
```yaml
global:
  resolve_timeout: 5m
  slack_api_url: "${SLACK_WEBHOOK_URL}"

route:
  group_by: ['alertname', 'service']
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h
  receiver: 'slack-warnings'
  routes:
    # Route critical Sev-1 alerts to both Slack #alerts-critical and Twilio SMS
    - match:
        severity: critical
      receiver: 'sms-and-slack-critical'

receivers:
  # Tier 1: Warning & Informational Alerts
  - name: 'slack-warnings'
    slack_configs:
      - channel: '#alerts-warnings'
        send_resolved: true
        color: '{{ if eq .Status "firing" }}warning{{ else }}good{{ end }}'
        title: '[{{ .Status | toUpper }}] {{ .CommonAnnotations.summary }}'
        text: >-
          *Description:* {{ .CommonAnnotations.description }}
          *Service:* `{{ .CommonLabels.service }}`
          *Severity:* `{{ .CommonLabels.severity }}`

  # Tier 2: Sev-1 Critical Outages
  - name: 'sms-and-slack-critical'
    slack_configs:
      - channel: '#alerts-critical'
        send_resolved: true
        color: '{{ if eq .Status "firing" }}danger{{ else }}good{{ end }}'
        title: '🚨 [CRITICAL OUTAGE] {{ .CommonAnnotations.summary }}'
        text: >-
          <!channel> *IMMEDIATE INTERVENTION REQUIRED*
          *Description:* {{ .CommonAnnotations.description }}
          *Service:* `{{ .CommonLabels.service }}`
          *Started:* {{ .StartsAt }}
    webhook_configs:
      - url: "http://alert-twilio:8096/alert"
        send_resolved: false
```

---

## 5. Component Topology & Deployment Nodes

Following the platform's **Dual-Droplet Private VPC Topology** ([`admin_droplet_infrastructure_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/admin_droplet_infrastructure_design.md)), monitoring components are isolated to prevent monitoring failure during platform overload:

### Droplet B (Air-Gapped Operations Node)
* **Prometheus:** Scrapes Droplet A metrics across the private VPC network (`10.106.0.0/16`). If Droplet A experiences high CPU or memory thrashing, Droplet B continues monitoring unaffected.
* **Alertmanager:** Evaluates rules, dedupes alerts, dispatches Slack webhooks, and enforces suppression/inhibition logic.
* **`alert-twilio` (Relay Container):** Lightweight Python/FastAPI forwarder (~25MB RAM) that accepts Alertmanager webhooks and triggers Twilio API calls.
* **Grafana:** Dashboards and historical visual reporting, accessible exclusively via the Tailscale WireGuard mesh (`tailscale0`).

### Droplet A (Core Public Platform Node)
* Exposes standard `/actuator/prometheus` endpoints on core microservices.
* Runs OpenResty Prometheus exporter (`nginx-lua-prometheus`) on edge ingress.
* Exposes cAdvisor/NodeExporter metrics for container CPU, memory, and restart counts.

---

## 6. Noise Suppression & Inhibition Rules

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

## 7. Implementation Checklist & Verification

When executing this plan:

- [ ] **Phase 1: Slack Workspace & Webhook Setup**
  - Create free Slack workspace (e.g. `alldare-ops.slack.com`).
  - Create channels: `#alerts-warnings` and `#alerts-critical`.
  - Install Slack's "Incoming WebHooks" integration and export `SLACK_WEBHOOK_URL` in `.env`.
- [ ] **Phase 2: Local Verification Harness**
  - Add Prometheus, Alertmanager, and `alert-twilio` to [`alldare-infrastructure/local-infrastructure/docker-compose.yml`](file:///home/ben/Projects/alldare/alldare-infrastructure/local-infrastructure/docker-compose.yml).
  - Point `alert-twilio`'s Twilio endpoint to [`alldare-sms-mock:8095`](file:///home/ben/Projects/alldare/alldare-sms-mock) to test SMS fan-out locally with zero carrier costs.
  - Trigger simulated 5xx errors and verify receipt in both Slack test channels and WireMock SMS journal.
- [ ] **Phase 3: Production Deployment to Droplet B**
  - Integrate Prometheus and Alertmanager into [`alldare-infrastructure/droplet-b-admin/docker-compose.prod.yml`](file:///home/ben/Projects/alldare/alldare-infrastructure/droplet-b-admin/docker-compose.prod.yml).
  - Verify VPC private network scrape endpoints between Droplet B and Droplet A.
  - Update [`docs/operations/pre_launch_checklist.md`](file:///home/ben/Projects/alldare/docs/operations/pre_launch_checklist.md) item 5 to verified.

---

## 8. Resolved Architectural Decisions

1. **Slack Notification Density for Warnings (`#alerts-warnings`):**
   * **Decision:** **Silent badges / unread counts only** (no audio rings or banner popups during development).
   * **Rationale:** Warning alerts (header spoof probes, failed login attempts, high memory utilization) are informational. They aggregate silently in `#alerts-warnings` for asynchronous inspection without disrupting active development focus.
2. **Twilio Emergency SMS Monthly Spend Ceiling:**
   * **Decision:** **$5.00 / month hard spend cap**.
   * **Rationale:** At ~$0.0079 per SMS, a $5.00/mo cap permits approximately **630 emergency outage messages per month**. This provides more than enough headroom for real Sev-1 incidents and multi-recipient fan-out, while functioning as an ironclad circuit breaker against runaway billing in case of an unhandled alert loop.
