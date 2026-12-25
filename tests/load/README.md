# Harborline Platform — k6 Load & Capacity Testing Suite (`tests/load`)

This directory houses the **k6 distributed load and performance testing suite** for the Harborline Platform.

It evaluates high-concurrency capacity and ensures Service Level Objectives (SLOs) are maintained across:
* **Strategy B Live Chunked MP3 Streaming:** Validates audio buffer latency and bandwidth throughput under concurrent listener spikes.
* **RSS 2.0 / Atom 1.0 Syndication:** Benchmarks XML generation and gateway caching under feed reader polling.
* **Edge Ingress & Throttling:** Asserts OpenResty rate-limiting behaviors under volumetric burst attacks without 5xx proxy crashes.

---

## 1. Quick Start

### Recommended: Via Unified Platform CLI (`./harborline`)
```bash
# Run against active DigitalOcean Staging droplet (provisions ephemeral generator node in nyc3)
./harborline staging load

# Top-level test alias
./harborline test load

# Run against Cloudflare Edge CDN instead of direct gateway
./harborline staging load --target cloudflare

# Run specific scenario with custom duration
./harborline staging load --scenario rss-syndication
```

### Local Docker Execution (For Script Development)
```bash
cd tests/load

# Run stepped streaming load test against local stack
docker run --rm -i \
  -v "$(pwd):/tests" \
  -e TARGET_URL="http://host.docker.internal:8080" \
  grafana/k6:latest run /tests/scenarios/stepped-streaming.js
```

---

## 2. Directory Taxonomy

```text
tests/load/
├── package.json              # Development scripts & @types/k6 autocomplete
├── fixtures/
│   └── sample.mp3            # Lightweight seed audio for podcast publishing
├── scenarios/
│   ├── stepped-streaming.js  # Multi-stage stepped streaming scenario (50 -> 250 -> 500 VUs)
│   ├── rss-syndication.js    # Constant-rate RSS feed polling scenario (100 VUs)
│   └── rate-limit-burst.js   # Gateway burst scenario (300 req/sec) validating 429 throttling
├── lib/
│   ├── api-client.js         # REST discovery, header injection & dynamic self-seeding
│   ├── thresholds.js         # Centralized SLO threshold configurations
│   └── html-reporter.js      # Air-gapped standalone HTML dashboard generator
└── reports/                  # Generated test run outputs (git-ignored)
    ├── k6-report.html        # Interactive HTML performance dashboard
    └── k6-metrics.json       # Raw JSON metrics output
```

---

## 3. Performance SLO Thresholds

| Request Type | SLO Target | Rule Specification |
| :--- | :--- | :--- |
| **Audio Chunk Streaming** | $p_{95} < 120\text{ ms}$, $p_{99} < 250\text{ ms}$ | `'http_req_duration{type:stream}': ['p(95)<120', 'p(99)<250']` |
| **RSS / Show Metadata** | $p_{95} < 250\text{ ms}$, $p_{99} < 500\text{ ms}$ | `'http_req_duration{type:metadata}': ['p(95)<250', 'p(99)<500']` |
| **Error Rate** | $< 1\%$ non-429 failures | `'http_req_failed{expected_failure:false}': ['rate<0.01']` |

---

## 4. Reports & Dashboards

Each test run produces dual output:
1. **Terminal Console Summary:** Statistical breakdown of request counts, percentiles (min, avg, med, p90, p95, p99, max), and threshold statuses.
2. **Interactive HTML Dashboard:** Generated at `tests/load/reports/k6-report.html`. This self-contained dashboard includes visual latency tables, transfer totals, and pass/fail badges.
