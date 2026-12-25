# Documentation Guidelines for AI Agents (`docs/AGENTS.md`)

This directory contains the master strategic, architectural, business, and financial manifests for the Harborline Platform. Follow these rules and constraints strictly when analyzing, creating, or updating documentation in `docs/`.

---

## 1. Documentation Index & Core Manifests

The Harborline documentation suite is organized into six specialized domain folders:

### Business & Strategy (`docs/business/`)
| Document File | Purpose & Domain Scope |
| :--- | :--- |
| **`[business_plan.md](business/business_plan.md)`** | **Master Strategic Business Plan.** Contains executive summary, 2B MAU hyper-scale model, 315-user break-even, Benjamin King founder profile, 18-month use of funds, alternative non-VC funding models, and formal Section 17 citations. |
| **`[monetization_design.md](business/monetization_design.md)`** | **Master Creator Revenue Framework.** Defines `Harborline+` ($4.99/mo) and `Creator Pro` ($14.99/mo) SaaS tiers, 55%/20%/95% revenue splits, post earnings formulas, creator pool size equations, `harborline-statistics` view rules, Stripe Connect cadences, 18-day cash float, and automated ACH reconciliation. |
| **`[investor_pitch_evaluation.md](business/investor_pitch_evaluation.md)`** | **Investor Pitch Evaluation & Checklist.** Grade A- VC pitch evaluation memo, pushback countermeasures, CAC/LTV ratios, and pitch deck readiness checklist. |
| **`[phased_rollout_plan.md](business/phased_rollout_plan.md)`** | **Master Operational Phased Rollout Plan.** 4-Phase platform execution roadmap across microservices, infrastructure costs ($79.48/mo launch), monetization milestones, creator tools, and hyper-scale native ad engine. |
| **`[phase0_competitor_landscape.md](business/phase0_competitor_landscape.md)`** | **Phase 0 Competitor Landscape & Strategy.** In-depth competitive analysis of Harborline Publisher vs. Spotify for Podcasters, Buzzsprout, Transistor, and Repurpose.io; toolchain convergence; defensible moats. |

### Domain Feature Architectures (`docs/features/`)
| Document File | Purpose & Domain Scope |
| :--- | :--- |
| **`[podcast_design.md](features/podcast_design.md)`** | **Podcast & Vodcast Syndication Architecture (`harborline-podcasts`).** Phase 1 open RSS 2.0 / Atom 1.0 feed generation, iTunes/Apple XML extensions, Strategy B live chunked MP3 streaming proxy, and DAI audio monetization. |
| **`[phase0_design_document.md](features/phase0_design_document.md)`** | **Harborline Publisher Architecture Spec.** Phase 0 technical design document, local domains, Docker Compose topology, and component specs. |
| **`[commerce_design.md](features/commerce_design.md)`** | **Dedicated E-Commerce Architecture (`harborline-commerce`).** Dual model (Model A Shopify/WooCommerce sync + Model B MedusaJS / Shopizer headless storefronts), `stream:commerce:orders` Redis Stream payload, in-content product tags, and datastore schemas. |
| **`[ads_design.md](features/ads_design.md)`** | **Privacy Ad Network & Auction Architecture (`harborline-ads`).** 3-Phase Roadmap (Phase 1 zero-fill ad-free gateway, Phase 2 AdButler growth SaaS + advertiser portal, Phase 3 native Valkey 8.0 in-memory second-price auction), contextual signals, and ad filter policy rules. |
| **`[e2ee_messaging_design.md](features/e2ee_messaging_design.md)`** | **Signal Protocol E2EE Architecture.** Zero-knowledge encrypted relay model, X3DH key exchange, Double Ratchet algorithm, and client-side encrypted vault backups. |
| **`[group_management_design.md](features/group_management_design.md)`** | **Group Management Design.** Group identity ownership in `harborline-profiles`, role hierarchy, visibility controls, and Unix-style media permission integration. |
| **`[mobile_number_registration_design.md](features/mobile_number_registration_design.md)`** | **Mobile Phone Registration Architecture.** SMS OTP verification, anti-fraud rate limits, and secure account binding. |

### Infrastructure & Platform Topology (`docs/infrastructure/`)
| Document File | Purpose & Domain Scope |
| :--- | :--- |
| **`[master_infrastructure_plan.md](infrastructure/master_infrastructure_plan.md)`** | **Master Infrastructure Plan.** Dual-Droplet Private VPC topology, Zero-Trust ingress, Cloud Firewall matrix, Managed Postgres/Spaces, $80/mo break-even budget, and phased scaling roadmap. |
| **`[admin_droplet_infrastructure_design.md](infrastructure/admin_droplet_infrastructure_design.md)`** | **Dedicated Isolated Admin Droplet Architecture.** Air-gapped back-office node, Tailscale WireGuard mesh (`tailscale0`), zero open public ports, and VPC back-office orchestration. |
| **`[deployment_design.md](infrastructure/deployment_design.md)`** | **Production Cloud & CI/CD Strategy.** Option C DigitalOcean single 8GB Droplet + DO Managed Postgres 16 + DO Spaces CDN, migrating to Option B DOKS Kubernetes. |
| **`[production_cloud_provisioning_and_deployment_plan.md](infrastructure/production_cloud_provisioning_and_deployment_plan.md)`** | **Production Cloud Provisioning & Deployment Plan.** Option C architecture, sizing specifications, $79.48/mo budget breakdown, and 7-phase deployment topology. |

### Core Architecture & Performance (`docs/architecture/`)
| Document File | Purpose & Domain Scope |
| **`[feature_flag_experimentation_design.md](architecture/feature_flag_experimentation_design.md)`** | **Unleash Feature Flag & Experimentation Engine.** Droplet B control plane (`unleash-server`), Unleash Java SDK in `harborline-common`, SubscriptionTierStrategy, BFF pre-evaluation (`GET /api/v1/flags`), Angular route guards/templates, SSE kill switches, and ClickHouse A/B funnel analytics. |
| **`[valkey_chronicle_glide_messaging_architecture.md](architecture/valkey_chronicle_glide_messaging_architecture.md)`** | **Tiered Hybrid Messaging Architecture.** Chronicle Queue L1 WAL, Valkey 8.x Streams, and Valkey GLIDE Rust FFI driver for ultra-low latency event streaming. |
| **`[request_id_distributed_tracing_plan.md](architecture/request_id_distributed_tracing_plan.md)`** | **End-to-End Distributed Tracing Plan.** Request ID lifecycle across OpenResty, BFF, gRPC metadata interceptors, Outbox worker, and Grafana Loki. |
| **`[graalvm_native_migration_plan.md](architecture/graalvm_native_migration_plan.md)`** | **GraalVM 25 Native Image Migration Plan.** Phased AOT compilation strategy across stateless and stateful microservices with GraalVM 25 JIT fallback where incompatible libraries block AOT. |

### Future Plans (`docs/future_plans/`)
| Document File | Purpose & Domain Scope |
| :--- | :--- |
| **`[apple_sso_registration_and_authentication_plan.md](future_plans/apple_sso_registration_and_authentication_plan.md)`** | **Apple SSO Registration & Authentication Plan.** Web OIDC and native iOS `ASAuthorizationAppleIDCredential` Sign in with Apple design (tabled for future phase). |
| **`[droplet_a_telemetry_and_fleet_monitoring_implementation_plan.md](future_plans/droplet_a_telemetry_and_fleet_monitoring_implementation_plan.md)`** | **Droplet A Telemetry & Fleet Monitoring Plan.** Cross-droplet health probing, ClickHouse analytics aggregation, and container log aggregation roadmap for the Staff Admin control plane. |

### Operations, Security & Audits (`docs/operations/`)
| Document File | Purpose & Domain Scope |
| :--- | :--- |
| **[staging_verification_and_k6_report.md](operations/staging_verification_and_k6_report.md)** | **Dual-Droplet Staging Verification & Intra-VPC `k6` Load Report.** Historical Nov 27, 2026 run: 20+9 container Dual-Droplet deployment, 31/31 tests across 8 suites at that time (suite now covers 12 suites / 51 tests), `rss-syndication` / `rate-limit-burst` / `stepped-streaming` (500 VUs, 1.2 GB) load benchmarks, and golden snapshot inventory. |
| **`[staging_deployment_checklist.md](operations/staging_deployment_checklist.md)`** | **Staging Deployment Checklist.** Dual-Droplet Ephemeral Cloud credentials pre-flight, snapshot selection, automated verification (12 suites / 51 tests), and cost-halting teardown. |
| **`[phase0_staging_deployment_and_test_report.md](operations/phase0_staging_deployment_and_test_report.md)`** | **Phase 0 Staging Deployment & Functional Verification Report.** 13-container Phase 0 stack deployment on Droplet A, 100% pass rate (27/27 active tests) across remote functional Vitest suites, root-cause defect remediations, and cloud production recommendations. |
| **`[production_cloud_provisioning_runbook.md](operations/production_cloud_provisioning_runbook.md)`** | **Master Production Cloud Provisioning & Deployment Runbook.** Phase 0 step-by-step CLI execution: DigitalOcean Droplet A, Managed Postgres 16, Spaces CDN, Cloudflare Full Strict SSL, UFW hardening, and compose stack bringup. |
| **`[ephemeral_staging_runbook.md](operations/ephemeral_staging_runbook.md)`** | **Ephemeral Staging Environment Runbook.** Snapshot & Destroy lifecycle, ~98% staging cost reduction, < 2 min spin-up, and automated testing verification. |
| **`[operational_verification_runbook.md](operations/operational_verification_runbook.md)`** | **Operational Verification & Local Execution Runbook.** Local stack bootstrap, container mesh health, automated smoke test suite, and production deployment execution checklist. |
| **`[pre_launch_checklist.md](operations/pre_launch_checklist.md)`** | **Master Pre-Launch Security & Operational Checklist.** Edge spoof detection, JWT 4096-bit key rotation, CORS/CSP enforcement, rate limiting, and DAST scans. |
| **`[platform_review_2026_10_01.md](operations/platform_review_2026_10_01.md)`** | **Comprehensive Platform Audit Report (Oct 2026).** Detailed catalog of 61 security, architectural, and configuration findings across all repositories. |
| **`[incident_alerting_and_notification_plan.md](operations/incident_alerting_and_notification_plan.md)`** | **Master Incident Alerting & Notification Strategy Plan.** Slack Webhooks & Twilio SMS fan-out. |
| **`[rollback_and_disaster_recovery_runbook.md](operations/rollback_and_disaster_recovery_runbook.md)`** | **Master Rollback & Disaster Recovery Runbook.** 5-Tier recovery matrix, Unleash kill-switches, container rollbacks, database PITR, Archive-Before-Drop standards, selective table recovery (`restore-table.sh`), and postmortem protocol. |

---

## 2. Technical & Formatting Standards

### 1. Universal Mermaid Diagram & Graph Standards (Mermaid v9.1.7 Compatibility)
- **Supported Diagram Types:** Use universally supported Mermaid diagram types: `flowchart TD`, `flowchart LR`, `sequenceDiagram`, `erDiagram`, or `pie`.
- **Prohibited Types:** **DO NOT use experimental Mermaid diagram types like `timeline`**, as they fail to render in standard IDE Markdown renderers (IntelliJ, WebStorm, VS Code) and GitHub previewers.
- **Mermaid ER Diagram (`erDiagram`) Syntax Rules:**
  1. Modifiers on attribute lines MUST be strictly a single `PK` or `FK` (never combine like `PK, FK`, `PK FK`, or use `UK`). Place additional key references inside double quotes, e.g. `uuid comment_id PK "FK to comments.id"`.
  2. Types must be simple alphanumeric identifiers (e.g. `uuid`, `varchar`, `bigint`, `timestamp`, `boolean`, `jsonb`, `int`, `text`). Avoid special characters or spaces in type names.
  3. Never insert empty blank lines directly between ` ```mermaid ` and `erDiagram` or `flowchart TD`.
- **Node Labels & Escaping:** Quote node labels containing special characters, brackets, or parentheses (e.g. `id["Label (Extra Info)"]`). Avoid embedded HTML tags in labels. Escape dollar signs (`\$`) in text strings (e.g. `\$14.99/mo`) to prevent LaTeX math collisions.

### 2. LaTeX Mathematical Equations
- Format display equations using standard double dollar signs `$$ ... $$`.
- Format inline math using single dollar signs `$ ... $`.
- Ensure all financial, unit economic, and revenue allocation formulas match across `business_plan.md` and `monetization_design.md`.

### 3. File Links & Repository-Relative References
- Create clickable file links using repository-relative Markdown paths (e.g., `[monetization_design.md](business/monetization_design.md)` from `docs/AGENTS.md` or `[README.md](../README.md)`). Do not commit machine-local `file:///home/...` paths into repository documentation.
- Do not surround file link text with backticks (which breaks Markdown link rendering).

### 4. Citation & Empirical Grounding Rule (Mandatory)

> [!IMPORTANT]
> **ALL STATEMENTS OF FACT MUST BE CITED.**  
> Any statement of fact, market data projection, competitor financial statistic, regulatory claim, infrastructure benchmark (e.g. QPS throughput), support ticket rate, or user acquisition metric **MUST** be explicitly supported by a formal inline citation tag (`[1]`, `[2]`, etc.) referencing the formal sources compiled in **Section 17 of [`business_plan.md`](business/business_plan.md)**. Unsubstantiated claims of fact are strictly prohibited.

---

## 3. Financial & Operational Consistency Rules

When modifying any document in `docs/`, enforce strict consistency across these core platform constants:

* **Break-Even Threshold:** Exactly **315 active users** (95% free / 5% sub) on the **$69.00–$85.00/mo** launch DigitalOcean cloud footprint.
* **Direct Ad & Subscription Revenue Share:** **55% to Creator**, **45% to Harborline Platform**.
* **Derivative Original Audio Royalty Split:** **35% Visual Video Creator**, **20% Original Audio Author**, **45% Harborline Platform**.
* **Creator E-Commerce Payout Split:** **95% to Creator**, **5% Platform Transaction Fee**.
* **Retroactive Viral Escrow Window:** **60-Day Escrow Ledger** for non-monetized viral posts.
* **Payout Disbursement Terms:** Weekly Net-12 payouts every Friday via **Stripe Connect Express** ($25 minimum payout threshold).
* **Working Capital Cash Float:** **18-Day Cash Float Gap** ($2.57 \text{ weekly cycles}$) to front Net-30 remnant ad network payouts.
* **Equal Network Relay Priority:** E2EE messaging relay priority is **100% equal across free and paid tiers** on `stream:messaging:events`.

---

## 4. Operational Guardrails

- **Automated Git Operations Permitted:** Autonomous git staging, commits, and pushes are permitted. When pushing changes, agents must push to dedicated topic or feature branches to comply with Trunk-Based Development and the pre-push hook (which blocks direct pushes to `master`).
- **Trunk-Based Development (TBD):** All platform repositories are developed using Trunk-Based Development. The `master` branch is the authoritative, continually releasable trunk. Long-lived feature branches (`develop`, `staging`, `release/*`) are strictly prohibited. In-progress or incomplete features must merge directly to trunk dark/inactive behind feature flags (via `social.harborline.common.featureflag.FeatureFlagEvaluator` or client `@if (flags.isEnabled(...))`). Feature branches, when used, must be short-lived (< 24–48 hours) and integrated frequently. If the trunk breaks, repairing the trunk takes absolute priority over new feature development.
- **No Direct Commits to Master (Enforced via Pre-Push Hook & GitHub):** Direct commits and direct pushes to `master` are strictly prohibited across all platform repositories. Changes must arrive on `master` exclusively via pull requests merged or rebased (linear history) after clearing all automated CI status checks. This is enforced locally across all workspace repositories via the Git pre-push hook (`.githooks/pre-push`, installed via `./scripts/install-git-hooks.sh` or `./setup-workspace.sh`) and on the remote via GitHub Branch Protection / Rulesets.
- **Preserve Existing Comments & History:** Maintain all structural sections, tables, and mermaid diagrams unless explicitly instructed to refactor.

- **No Magic Values & Prohibition of Hardcoded Literals:** Never use magic strings or magic numbers across UI components, ViewModels, backend services, or repositories. In Java (Spring Boot), represent types, roles, and states using rich Enums, and use `@Value` or `@ConfigurationProperties` for external configurations rather than hardcoded environment strings. In TypeScript (Angular), use strict `readonly` Enums or string literal union types, and store application constants in environment configurations. User-facing strings must be localized via `strings.xml` / `Localizable.strings`, and route keys/stream keys must use centralized constants (e.g. `StreamKeys`, `SecurityConstants`, or `ApiRoutes`).
- **Clean Imports & Scope:** In Java, use only single-class imports (never wildcard imports like `import java.util.*;`) and avoid Fully Qualified Names (FQN) unless required to resolve naming collisions. In TypeScript, use named imports, avoid wildcard namespace imports (`import * as X`), and use explicit `import type` for type-only imports.
- **Shared Dependencies & Multi-Repo Strategy (DRY Principle):** Do not duplicate code, logic, or constants across components. Any configuration values, shared constants, or shared DTO types referenced across more than one repository must be extracted into a common shared dependency (`harborline-common`, `harborline-common-stateful`, or shared npm package). Do NOT duplicate code or constants locally to bypass this rule.
- **Control Flow (Fail-Fast Coding Style):** Strictly follow the fail-fast coding style using guard clauses at the top of methods/functions. Minimize code nesting, complex loops, and deep conditional `if/else` blocks.
- **Object-Oriented Design & Architecture (SOLID Principles in Spring & Angular):** Enforce SRP (restrict stereotypes to a single domain responsibility, never leak DB or HTTP logic into core business services), OCP (prefer polymorphism over rigid switch/case or if/else), LSP (honor parent contracts), ISP (keep interfaces small and client-specific), and DIP (leverage framework native DI via constructor injection / Angular `inject()`; never field-inject with `@Autowired` or manually instantiate services via `new`).
