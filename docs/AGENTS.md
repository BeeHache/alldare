# Documentation Guidelines for AI Agents (`docs/AGENTS.md`)

This directory contains the master strategic, architectural, business, and financial manifests for the Alldare Platform. Follow these rules and constraints strictly when analyzing, creating, or updating documentation in `docs/`.

---

## 1. Documentation Index & Core Manifests

| Document File | Purpose & Domain Scope |
| :--- | :--- |
| **`[phased_rollout_plan.md](file:///home/ben/Projects/alldare/docs/phased_rollout_plan.md)`** | **Master Operational Phased Rollout Plan.** 4-Phase platform execution roadmap across microservices, infrastructure costs ($79.48/mo launch), monetization milestones, creator tools, and hyper-scale native ad engine. |
| **`[business_plan.md](file:///home/ben/Projects/alldare/docs/business_plan.md)`** | **Master Strategic Business Plan.** Contains executive summary, 2B MAU hyper-scale model, 315-user break-even, Benjamin King founder profile, 18-month use of funds, alternative non-VC funding models, and formal Section 17 citations. |
| **`[investor_pitch_evaluation.md](file:///home/ben/Projects/alldare/docs/investor_pitch_evaluation.md)`** | **Investor Pitch Evaluation & Checklist.** Grade A- VC pitch evaluation memo, pushback countermeasures, CAC/LTV ratios, and pitch deck readiness checklist. |
| **`[monetization_design.md](file:///home/ben/Projects/alldare/docs/monetization_design.md)`** | **Master Creator Revenue Framework.** Defines `Alldare+` ($4.99/mo) and `Creator Pro` ($14.99/mo) SaaS tiers, 55%/20%/95% revenue splits, post earnings formulas, creator pool size equations, `alldare-statistics` view rules, Stripe Connect cadences, 18-day cash float, and automated ACH reconciliation. |
| **`[commerce_design.md](file:///home/ben/Projects/alldare/docs/commerce_design.md)`** | **Dedicated E-Commerce Architecture (`alldare-commerce`).** Dual model (Model A Shopify/WooCommerce sync + Model B MedusaJS / Shopizer headless storefronts), `stream:commerce:orders` Redis Stream payload, in-content product tags, and datastore schemas. |
| **`[ads_design.md](file:///home/ben/Projects/alldare/docs/ads_design.md)`** | **Privacy Ad Network & Auction Architecture (`alldare-ads`).** 3-Phase Roadmap (Phase 1 zero-fill ad-free gateway, Phase 2 AdButler growth SaaS + advertiser portal, Phase 3 native Valkey 8.0 in-memory second-price auction), contextual signals, and ad filter policy rules. |
| **`[deployment_design.md](file:///home/ben/Projects/alldare/docs/deployment_design.md)`** | **Production Cloud & CI/CD Strategy.** Option C DigitalOcean single 8GB Droplet + DO Managed Postgres 16 + DO Spaces CDN, migrating to Option B DOKS Kubernetes. |
| **`[podcast_design.md](file:///home/ben/Projects/alldare/docs/podcast_design.md)`** | **Podcast & Vodcast Syndication Architecture (`alldare-podcasts`).** Phase 1 open RSS 2.0 / Atom 1.0 feed generation, iTunes/Apple XML extensions, Strategy B live chunked MP3 streaming proxy, and DAI audio monetization. |
| **`[phase0_competitor_landscape.md](file:///home/ben/Projects/alldare/docs/phase0_competitor_landscape.md)`** | **Phase 0 Competitor Landscape & Strategy.** In-depth competitive analysis of Alldare Publisher vs. Spotify for Podcasters, Buzzsprout, Transistor, and Repurpose.io; toolchain convergence; defensible moats. |
| **`[phase0_design_document.md](file:///home/ben/Projects/alldare/docs/phase0_design_document.md)`** | **Alldare Publisher Architecture Spec.** Phase 0 technical design document, local domains, Docker Compose topology, and component specs. |
| **`[e2ee_messaging_design.md](file:///home/ben/Projects/alldare/docs/e2ee_messaging_design.md)`** | **Signal Protocol E2EE Architecture.** Zero-knowledge encrypted relay model, X3DH key exchange, Double Ratchet algorithm, and client-side encrypted vault backups. |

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

### 3. File Links & Absolute References
- Create clickable file links using GitHub-style Markdown syntax with the `file://` scheme (e.g., `[monetization_design.md](file:///home/ben/Projects/alldare/docs/monetization_design.md)`).
- Do not surround file link text with backticks (which breaks Markdown link rendering).

### 4. Citation & Empirical Grounding Rule (Mandatory)

> [!IMPORTANT]
> **ALL STATEMENTS OF FACT MUST BE CITED.**  
> Any statement of fact, market data projection, competitor financial statistic, regulatory claim, infrastructure benchmark (e.g. QPS throughput), support ticket rate, or user acquisition metric **MUST** be explicitly supported by a formal inline citation tag (`[1]`, `[2]`, etc.) referencing the formal sources compiled in **Section 17 of [`business_plan.md`](file:///home/ben/Projects/alldare/docs/business_plan.md)**. Unsubstantiated claims of fact are strictly prohibited.

---

## 3. Financial & Operational Consistency Rules

When modifying any document in `docs/`, enforce strict consistency across these core platform constants:

* **Break-Even Threshold:** Exactly **315 active users** (95% free / 5% sub) on the **$69.00–$85.00/mo** launch DigitalOcean cloud footprint.
* **Direct Ad & Subscription Revenue Share:** **55% to Creator**, **45% to Alldare Platform**.
* **Derivative Original Audio Royalty Split:** **35% Visual Video Creator**, **20% Original Audio Author**, **45% Alldare Platform**.
* **Creator E-Commerce Payout Split:** **95% to Creator**, **5% Platform Transaction Fee**.
* **Retroactive Viral Escrow Window:** **60-Day Escrow Ledger** for non-monetized viral posts.
* **Payout Disbursement Terms:** Weekly Net-12 payouts every Friday via **Stripe Connect Express** ($25 minimum payout threshold).
* **Working Capital Cash Float:** **18-Day Cash Float Gap** ($2.57 \text{ weekly cycles}$) to front Net-30 remnant ad network payouts.
* **Equal Network Relay Priority:** E2EE messaging relay priority is **100% equal across free and paid tiers** on `stream:messaging:events`.

---

## 4. Operational Guardrails

- **No Automatic Git Commits:** **DO NOT automatically commit code or documentation.** File modifications must stop at the local filesystem layer.
- **Preserve Existing Comments & History:** Maintain all structural sections, tables, and mermaid diagrams unless explicitly instructed to refactor.

- **Prohibition of Hardcoded Literals:** Avoid inline hardcoded string literals, raw route paths, or magic numbers across UI components, ViewModels, backend services, or repositories. User-facing strings must be localized via `strings.xml` / `Localizable.strings`, and route keys must use centralized constants (e.g. `StreamKeys`, `SecurityConstants`, or `BuildKonfig`).
