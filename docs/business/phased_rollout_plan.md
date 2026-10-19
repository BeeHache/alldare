# Alldare Platform — Master Phased Rollout Plan

> **Document Status:** Master Operational Execution Roadmap  
> **Master References:** [`docs/business/business_plan.md`](file:///home/ben/Projects/alldare/docs/business/business_plan.md), [`docs/features/ads_design.md`](file:///home/ben/Projects/alldare/docs/features/ads_design.md), [`docs/business/monetization_design.md`](file:///home/ben/Projects/alldare/docs/business/monetization_design.md), [`docs/features/commerce_design.md`](file:///home/ben/Projects/alldare/docs/features/commerce_design.md), [`docs/infrastructure/deployment_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/deployment_design.md)  

---

## Executive Summary & Rollout Roadmap Overview

The **Alldare Platform** is deployed in **5 Strategic Execution Phases** (starting with **Phase 0** pre-launch podcast studio & syndication) designed to balance capital efficiency, infrastructure stability, and creator revenue growth. By capping initial infrastructure costs at **~$79.48 / month**, the platform achieves **100% break-even profitability at just 315 active users**.

```mermaid
flowchart TD
    P0["Phase 0: Alldare Publisher (Pre-Launch / Months -2 to 0)<br/>• Standalone Creator Publishing Studio & RSS Engine<br/>• Automated RSS 2.0 / Atom 1.0 Feed Generation & Directory Syndication<br/>• Zero Internal Social Feed (Pure B2B Creator Publishing Tool)<br/>• Goal: Onboard Audio/Video Creators & Build Catalog Before Feed Launch"] --> P1

    P1["Phase 1: Lean Launch MVP (Months 1–3)<br/>• Option C Droplet Stack ($79.48/mo or $228.48/mo with AdButler)<br/>• Microservices: api, feeds, posts, ads, podcasts (RSS Syndication)<br/>• Messaging: Chronicle Queue WAL + Apache Kvrocks + Valkey Cache (GLIDE)<br/>• Monetization: Alldare+ ($4.99/mo) & AdButler Initial Partner"] --> P2

    P2["Phase 2: Creator Growth & E-Commerce (Months 4–8)<br/>• alldare-financial & alldare-commerce (Shopify/MedusaJS)<br/>• Alldare Creator Pro ($14.99/mo) & ClickHouse Analytics<br/>• 60-Day Retroactive Viral Escrow & Audio Royalties (20%/35%)<br/>• Target: 1,000 to 50,000 Active Users"] --> P3

    P3["Phase 3: Direct Brand Marketplace (Months 9–14)<br/>• Messaging Evolution: Migrate Kvrocks to Redpanda (Kafka API & Tiered S3 Storage)<br/>• alldare-ads Phase 2 (AdButler SaaS @ $149/mo, $10–$30 CPM)<br/>• Self-Serve Advertiser Portal for Direct Brand Campaigns<br/>• Target: 50,000 to 500,000 Active Users"] --> P4

    P4["Phase 4: Native Engine Hyper-Scale (Months 15–24+)<br/>• Distributed Redpanda Event Mesh & Valkey 8.0 Auction Engine<br/>• Multi-Region Kubernetes & Regional S3 Edge CDN<br/>• Margin Optimization: $0 Ad Server SaaS Fees<br/>• Target: 500,000 to 2,000,000+ Active Users"]
```

---

## Phase 0: Alldare Publisher — Podcast & Vodcast Publishing Studio & RSS Engine (Pre-Launch / Months -2 to 0)

### 🎯 Primary Objectives
* **Lean External Import Workflow:** Creators record and edit audio/video podcasts using their preferred mobile or desktop editing software (**CapCut, Descript, Ferrite, Audacity, Premiere Pro, GarageBand**), then import finalized `.mp3` or `.mp4` media files into Alldare.
* **SaaS Subscription Integration:** Podcast & Vodcast hosting is **included with the `Alldare Creator Pro` subscription ($14.99/mo)**, bundling S3 media storage, open RSS syndication, DAI ad monetization, 95% storefront, and ClickHouse analytics.
* Automated **RSS 2.0 / Atom 1.0** feed generation with full Apple Podcasts, Spotify, and iTunes XML spec compliance.
* Monetize syndicated feeds dynamically via **Dynamic Audio Injection (DAI)** and video ad insertion (55% creator share / 45% platform cut).
* Seed the Alldare platform with high-value podcast content and creator catalogs prior to full Phase 1 social feed rollout.

### 🏗️ Infrastructure & Microservices Topology
* **Services Active:** `alldare-media` (4K/HD video transcoding & S3 media storage), `alldare-podcasts` (RSS/Atom XML generation & Strategy B MP3/MP4 live stream proxy), `alldare-ads` (DAI sponsor ad response), `alldare-profiles` (creator identity, podcast channel metadata, & social graph).
* **Tiered Messaging & Cache Architecture:**
  * **Outbox L1 WAL:** In-process off-heap Chronicle Queue (`/var/log/alldare/outbox/{service}`) delivering <1µs durability and eliminating database dead-tuple bloat.
  * **Persistent Event Streams:** Apache Kvrocks (`messaging:6379` - disk-backed RocksDB engine) via Valkey GLIDE Rust FFI driver.
  * **In-Memory Cache:** Valkey 8.0 (`cache:6380` - in-memory `allkeys-lru`).
  * **Database:** PostgreSQL 16 (transactional domain entities only; legacy `outbox` table retired).
* **Creator Upload Client:** Web UI portal & KMP mobile upload interface for file drag-and-drop, episode artwork upload, show notes / chapter metadata tagging, and one-click RSS directory syndication.

### 💰 Monetization & Creator Revenue Engine
* **Dynamic Audio/Video Ad Injection (DAI):** Streams monolithic `.mp3` / `.mp4` enclosure files (`GET /podcasts/stream/{episode_id}.mp3`) with pre-roll and mid-roll sponsor spots.
* **Audio CPM Payouts:** Yields **$15.00–$50.00+ Audio CPMs** with **55% creator share** paid out weekly once threshold is met.

---

## Phase 1: Lean Bootstrap MVP Launch (Months 1–3)

### 🎯 Primary Objectives
* Deploy baseline production microservices stack on single DigitalOcean Droplet (Option C).
* Launch **`Alldare+`** ($4.99/mo) ad-free consumer subscriptions and **Open RSS 2.0 / Atom 1.0 Podcast Syndication**.
* Reach **315 active users** to achieve self-sustaining operational profitability.

### 🏗️ Infrastructure & Microservices Topology
* **Operating Budget:** **~$79.48 / month** (Single 8GB Droplet + DO Managed Postgres 16 + DO Spaces S3 CDN + Chatwoot container; or ~$228.48/mo with AdButler SaaS).
* **Messaging & Caching Infrastructure:**
  * **Persistent Streams:** Apache Kvrocks (`messaging:6379`) with ultra-low memory footprint (<250MB RAM baseline), co-located on Droplet without adding infrastructure cost.
  * **Outbox Engine:** Off-heap Chronicle Queue WAL L1 directly streaming batches to Kvrocks via Valkey GLIDE Rust FFI client.
  * **Cache:** Valkey 8.0 (`cache:6380`) providing ephemeral caching for feeds and session state.
* **Deployed Microservice Mesh:**
  * [`alldare-web`](file:///home/ben/Projects/alldare/alldare-web): Angular 19 Web UI & OpenResty edge proxy.
  * [`alldare-mobile`](file:///home/ben/Projects/alldare/alldare-mobile): KMP Android/iOS apps (Jetpack Compose / SwiftUI).
  * [`alldare-api`](file:///home/ben/Projects/alldare/alldare-api): BFF gRPC gateway orchestrator.
  * [`alldare-auth`](file:///home/ben/Projects/alldare/alldare-auth): OAuth2 / OIDC authentication & JWT signing.
  * [`alldare-posts`](file:///home/ben/Projects/alldare/alldare-posts): Post ingestion & content state.
  * [`alldare-feeds`](file:///home/ben/Projects/alldare/alldare-feeds): Timeline fan-out engine (Apache Kvrocks streams via Valkey GLIDE).
  * [`alldare-comments`](file:///home/ben/Projects/alldare/alldare-comments): Threaded interaction trees.
  * [`alldare-profiles`](file:///home/ben/Projects/alldare/alldare-profiles): User identity & social graph.
  * [`alldare-media`](file:///home/ben/Projects/alldare/alldare-media): 4K GPU video transcoding & S3 storage.
  * [`alldare-ads`](file:///home/ben/Projects/alldare/alldare-ads): **Phase 1 AdButler gRPC-to-REST Proxy**.
  * [`alldare-podcasts`](file:///home/ben/Projects/alldare/alldare-podcasts): **Open RSS 2.0 / Atom 1.0 Podcast Syndication & Strategy B MP3 Stream Proxy**.
  * [`alldare-statistics`](file:///home/ben/Projects/alldare/alldare-statistics): ClickHouse analytics & 3-second view verification.
  * **`alldare-support`** *(Planned)*: Chatwoot SLA support desk (<24h Free, <4h `Alldare+`).
* **Security & Ingress Quality Gates:** Automated DAST verification pipeline via OWASP ZAP container (`zap-api-scan.py`) validating OpenAPI contract boundaries, zero-trust JWT enforcement, and OpenResty TLS/CORS hygiene prior to production releases.

### 💰 Monetization & Creator Revenue Engine
* **55% Direct Ad Revenue Share:** Distributed to creators via manual/batch initial weekly payouts.
* **Remnant Network Ads:** Ad-Free Zero-Fill Gateway Mode (`has_winner = false`) prior to direct brand sponsor onboarding.
 
---

## Phase 2: Creator Growth & E-Commerce Onboarding (Months 4–8)

### 🎯 Primary Objectives
* Initialize financial ledger and e-commerce microservices (`alldare-financial` & `alldare-commerce`).
* Scale active user base from **1,000 to 50,000 users**.
* Launch **`Alldare Creator Pro`** ($14.99/mo) SaaS suite and **60-Day Retroactive Viral Escrow**.

### 🏗️ Microservices Introduced
* **`alldare-financial`:** Automated Stripe Connect Express payouts, 60-day Retroactive Viral Escrow ledger, Net-12 Friday ACH wire reconciliation.
* **`alldare-commerce`:** Dual Operating Model (Model A Shopify/WooCommerce sync + Model B MedusaJS / Shopizer headless storefronts with 95% creator payout).

### 🌐 Infrastructure & Cluster Evolution
* **Docker Swarm Clustering:** Transition from single-node Docker Compose to a 2–3 node **Docker Swarm cluster** (1 Manager + 1–2 Workers) in `alldare-vpc-nyc3`, providing true zero-downtime rolling deployments (`order: start-first`), automated container self-healing, and load-balanced routing mesh across Droplets without the operational overhead or 2GB/node RAM tax of Kubernetes.
* **Database Sizing:** Upgrade DO Managed PostgreSQL 16 cluster to 4 GB RAM ($60/mo) with connection pool expansion.

### 🚀 Key Feature Launches
1. **`Alldare Creator Pro` ($14.99/mo):** Deep ClickHouse analytics, retention heatmaps, priority GPU 4K 60fps queues, team RBAC seats.
2. **60-Day Retroactive Viral Escrow:** Non-monetized viral creators automatically earn ad revenue held in escrow; disburse upon linking bank account.
3. **Original Audio Royalty Split:** Independent musicians earn **20% royalties** whenever third-party creators reuse their audio in videos (35% to video creator, 45% to platform).
4. **Expanded Contextual Ad Partners:** Integrate Carbon Ads and Playwire into `alldare-ads` proxy for broader lifestyle and gaming ad fill.

---

## Phase 3: Direct Brand Marketplace & Scale (Months 9–14)

### 🎯 Primary Objectives
* Transition `alldare-ads` to **Phase 2 Growth Mode** (AdButler REST API @ $149/mo).
* Launch the self-serve **Advertiser Portal** for direct brand campaigns ($10.00–$30.00+ CPM).
* Scale user base from **50,000 to 500,000 active users**.

### 🏗️ Infrastructure Footprint
* **Option B Seed-Funded Growth Stack:** DO Managed PostgreSQL Cluster + 2 App Compute Nodes ($5,350/mo including creator acquisition grants & float buffer).

### 🚀 Key Feature Launches
1. **Self-Serve Advertiser Portal:** Brands directly create campaigns, select contextual keywords/categories, and bid on in-feed placements.
2. **Signal Protocol Group E2EE Messaging:** Group encrypted messaging (`stream:groups` & `stream:messaging:events`).
3. **Mobile Number Registration & Anti-Sybil:** SMS verification engine preventing bot farm view manipulation.
4. **Dedicated Partner Managers:** <1 hour SLA response for `Alldare Creator Pro` subscribers via Chatwoot live chat.
5. **IAB Tech Lab Membership & Independent Audit:** Formal IAB Tech Lab corporate onboarding and accredited third-party audit (e.g., BPA Worldwide) to attain official IAB-certified podcast measurement for enterprise brand advertisers.

### 🔄 Messaging Infrastructure Evolution: Redpanda Cutover
* **Migration Trigger:** Active user base crossing 50,000 users and consumer replicas expanding beyond 3–5 instances per microservice.
* **Architecture Transition (Apache Kvrocks ➔ Redpanda):**
  * **Deterministic Consumer Partitioning:** Replaces manual Redis stream key sharding with native Kafka topic partitions, automated consumer group heartbeats, and deterministic consumer rebalancing.
  * **Tiered Cloud Storage:** Enables Redpanda to automatically offload cold event segments directly to cheap DigitalOcean Spaces / S3 object storage while retaining seamless consumer offset seekability, eliminating local NVMe disk capacity ceilings.
  * **Zero Domain Refactoring:** Because all events are centrally defined in Protobuf (`alldare-common`) and published via `TransactionalOutboxCoordinator`, cutover is isolated to swapping the sequential worker (`ChronicleOutboxFlusher`) from Valkey GLIDE to a Spring `KafkaTemplate` with zero domain business logic changes.

---

## Phase 4: Native Engine Hyper-Scale & Global Expansion (Months 15–24+)

### 🎯 Primary Objectives
* Transition `alldare-ads` to **Phase 3 Native Engine** (Valkey 8.0 in-memory second-price auction running in <50ms p99 latency).
* Eliminate all third-party ad server SaaS fees ($0/mo SaaS cost).
* Scale platform to **500,000 to 2,000,000+ active users**.

### 🏗️ Architecture & Margin Optimization
* **Native In-House Ad Auction:** High-throughput second-price clearing auction formula ($P_{\text{clearing}} = \max(P_{\text{runner\_up}} + \$0.01, P_{\text{floor}})$).
* **Distributed Redpanda Event Backbone:** Multi-region Redpanda cluster managing Kafka-native event distribution with automated S3 tiered storage, paired with in-memory Valkey clusters for sub-millisecond caching.
* **Multi-Region Deployment:** Kubernetes cluster with multi-region DigitalOcean / AWS nodes and regional S3 edge proxying.
* **International Creator Payouts:** Global Stripe Connect Express ACH, Wire, and SEPA payouts.

---

## Phased Feature & Microservice Matrix

| Feature / Capability | Phase 0 (Pre-Launch) | Phase 1 (Mo 1-3) | Phase 2 (Mo 4-8) | Phase 3 (Mo 9-14) | Phase 4 (Mo 15-24+) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Active User Target** | **Pre-Launch Creators** | **315 – 1,000** | **1,000 – 50,000** | **50,000 – 500,000** | **500,000 – 2,000,000+** |
| **Monthly Infra Expense** | **~$69.00 / mo** | **~$79.48 / mo** | **~$350 / mo** | **~$5,350 / mo** | **Usage-Based Scale** |
| **Recording Studio Suite** | ✅ Podcast Studio | ✅ Podcast Studio | ✅ Advanced Studio | ✅ Advanced Studio | ✅ Enterprise Studio |
| **Consumer Sub (`Alldare+`)** | ❌ Planned | ✅ $4.99/mo | ✅ $4.99/mo | ✅ $4.99/mo | ✅ $4.99/mo |
| **Creator Sub (`Creator Pro`)** | ❌ Planned | ❌ Planned | ✅ $14.99/mo | ✅ $14.99/mo | ✅ $14.99/mo |
| **Messaging & Streaming** | Chronicle L1 + Kvrocks + Valkey Cache | Chronicle L1 + Kvrocks + Valkey Cache | Chronicle L1 + Kvrocks + Valkey Cache | 🔄 Migration: Redpanda + Tiered S3 | Redpanda Cluster + Tiered S3 Storage |
| **Ad Engine (`alldare-ads`)** | Audio DAI Proxy | AdButler Proxy | Carbon Ads Proxy | AdButler ($149/mo) | Native Valkey 8.0 Engine |
| **Podcast Engine (`alldare-podcasts`)** | ✅ RSS/Atom Studio | ✅ Open RSS/Atom & DAI | ✅ Open RSS/Atom & DAI | ✅ Open RSS/Atom & DAI | ✅ Open RSS/Atom & DAI |
| **Ad CPM Rates** | $15.00 – $50.00+ Audio CPM | $10.00 – $30.00+ CPM | $10.00 – $30.00+ CPM | $10.00 – $30.00+ CPM | $10.00 – $30.00+ CPM |
| **Measurement Certification** | In-House Verification | In-House Verification | In-House Verification | ✅ IAB Tech Lab Audit | ✅ Annual IAB Recertification |
| **E-Commerce (`alldare-commerce`)** | ❌ Planned | ❌ Planned | ✅ Model A & Model B | ✅ Model A & Model B | ✅ Native Hyper-Scale |
| **Payout Engine (`alldare-financial`)**| Direct Payouts | Batch Payouts | ✅ Stripe Connect Net-12 | ✅ Stripe Connect Net-12 | ✅ Global Automated Payouts |
| **Viral Escrow Engine** | ❌ Planned | ❌ Planned | ✅ 60-Day Escrow Ledger | ✅ 60-Day Escrow Ledger | ✅ 60-Day Escrow Ledger |
| **Support SLA (`alldare-support`)**| Creator Support | <24h Free / <4h Plus | <24h Free / <4h Plus | <1h Pro Live Chat | <1h Pro Live Chat |
