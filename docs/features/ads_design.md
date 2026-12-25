# Privacy-Aligned Ad Network & In-House Auction Engine (`harborline-ads`) — Design Document

> **Document Status:** Master Architecture & Technical Design Document  
> **Target Service:** `harborline-ads`  
> **Cross-References:** `[monetization_design.md](../business/monetization_design.md)` (Creator Splits & Payouts), `[deployment_design.md](../infrastructure/deployment_design.md)` (Container Mesh)  

---

## 1. Executive Summary & Core Architectural Goals

The **`harborline-ads`** microservice provides a privacy-first, contextual advertising network for the Harborline Platform. It replaces traditional surveillance-based ad networks (Meta, Google, TikTok) that track users across the web with cross-site pixels and cookies `[1]`.

Harborline enforces **100% Contextual Ad Targeting**, serving ads based strictly on content context (hashtags, video category, post text) and coarse location (country/city). Zero user PII, cross-site cookies, or behavioral tracking profiles are ever collected, stored, or sold.

At launch, the **`harborline-ads`** microservice is deployed as the centralized ad engine gateway. Internal microservices (`harborline-api`, `harborline-feeds`) communicate with `harborline-ads` via **gRPC**. In Phase 1, `harborline-ads` operates in **Ad-Free Zero-Fill Gateway Mode**, immediately returning `has_winner = false` over gRPC to ensure zero ads are injected into user feeds until direct brand ad server integrations are onboarded.

```mermaid
flowchart TD
    AdRequest["Internal Service Call (harborline-api / harborline-feeds)"] --> SubscriberCheck{"Is User an Harborline+ Subscriber?"}

    SubscriberCheck -->|"Yes ($4.99/mo)"| FilterAds["100% Ad Filtered Out<br/>(Zero Third-Party Ads Rendered)"]
    SubscriberCheck -->|"No (Free Tier)"| gRPCCall["gRPC Call (ads.proto)<br/>to harborline-ads Microservice"]

    gRPCCall --> PhaseCheck{"Phase Architecture"}

    PhaseCheck -->|"Phase 1 Launch Gateway"| ZeroFillGateway["harborline-ads Zero-Fill Gateway<br/>(Returns has_winner = false)"]
    PhaseCheck -->|"Phase 2 Growth"| AdButlerProxy["harborline-ads SaaS Proxy<br/>(AdButler + Direct Brands)"]
    PhaseCheck -->|"Phase 3 Native"| InHouseAuction["harborline-ads Native Engine<br/>(Valkey 8.0 In-Memory Second-Price Auction)"]

    ZeroFillGateway & AdButlerProxy & InHouseAuction --> ServeAd["Return Standard Ad Response over gRPC"]
```

### Key Architectural Goals
- **Privacy-Preserving:** Zero third-party tracking pixels, cookies, or external DSP data sharing.
- **Unified gRPC Interface:** Internal services issue gRPC requests (`ads.proto`) to `harborline-ads`, decoupling the platform mesh from underlying ad providers.
- **Phase 1 Zero-Fill Mode:** `harborline-ads` returns `has_winner = false` over gRPC to guarantee an ad-free clean feed at launch.
- **Ultra-Low Latency:** Target complete auction execution in **<50ms p99 end-to-end** when native Phase 3 Valkey 8.0 engine is active.
- **Second-Price Auction Mechanics:** Fair market clearing price formula: $P_{\text{clearing}} = \max(P_{\text{runner\_up}} + \$0.01, P_{\text{floor}})$.
- **Event-Driven Telemetry:** Stream logging to `stream:ads:impressions` and `stream:ads:clicks` for `harborline-statistics` reporting and `harborline-financial` accounting.

---

## 2. Ad Server Infrastructure Roadmap & SaaS Alternatives Evaluation

To balance launch speed with long-term margin control, Harborline implements a **3-Phase Advertising Roadmap**:
- **Phase 1 (Launch - Zero-Fill Gateway):** The `harborline-ads` microservice is deployed from day one as an internal **ad-free gRPC gateway** ($0/month SaaS cost). Internal services issue gRPC requests (`ads.proto`) to `harborline-ads`, which returns `has_winner = false` so zero ads are served.
- **Phase 2 (Growth):** Extend `harborline-ads` to support commercial REST API ad server SaaS (**AdButler** @ $149/mo) and launch the self-serve **Advertiser Portal** for direct brand campaigns ($10.00–$30.00+ CPM).
- **Phase 3 (Hyper-Scale):** Transition 100% to **`harborline-ads`** native Spring Boot 4.x / Valkey 8.0 in-memory second-price auction engine, replacing AdButler and eliminating all third-party ad server SaaS fees.

### 2.1 Ad Infrastructure Alternatives Matrix

| Ad Infrastructure Provider | Architecture Type | Monthly SaaS Cost | Evaluation & Strategic Recommendation |
| :--- | :--- | :--- | :--- |
| **Zero-Fill Gateway (Phase 1)** ⭐ | Native gRPC Ad Gateway | **$0 / month** | **Recommended Launch Gateway (Phase 1).** `harborline-ads` returns `has_winner = false` over gRPC, serving 0 ads until direct brand sponsorships are active. |
| **AdButler (Recommended Growth SaaS)** ⭐ | Commercial REST API SaaS | **$149 / month** (Up to 1M impressions) | **Recommended Growth SaaS Provider (Phase 2).** Enables direct brand campaign sales and powers the self-serve advertiser portal prior to native engine rollout. |
| **Custom In-House Engine (`harborline-ads`)** ⭐ | Native Spring Boot Microservice | **$0 SaaS Fees** | **Recommended Target Engine (Phase 3).** Replaces third-party SaaS fees with a native second-price auction running in Valkey 8.0. |
| **Carbon Ads (by BuySellAds)** ⭐ | Privacy Contextual Ad Network | **$0 / month** (Pays Harborline 70% rev-share) | **Recommended Contextual Remnant Partner.** Single unobtrusive card per page; 100% contextual targeting for tech, design, and creator tools ($2.00–$6.00 CPM). |
| **Playwire** | Gaming & Creator Video Network | Revenue Share | **Recommended Gaming & Video Partner.** Privacy-safe contextual video units and native in-feed card placements for gaming and youth culture ($3.00–$8.00 CPM). |
| **Ezoic (Contextual Engine)** | AI Contextual Ad Engine | Revenue Share | **Recommended General Media Engine.** Machine-learning contextual ad server operating without third-party tracking cookies ($4.00–$12.00 CPM). |
| **Raptive / Mediavine** | Premium Creator Network | Revenue Share | **High-CPM Creator Partner.** High-payout creator network using first-party contextual identity matching ($15.00–$30.00+ CPM). |
| **Kevel (Adzerk)** | Commercial REST API SaaS | $250 – $500+ / month | Viable commercial SaaS alternative to AdButler; higher starter tier cost. |
| **Revive Adserver** | Open-Source Self-Hosted | $0 / month (PHP/MySQL) | Requires separate PHP server maintenance; less ideal for Java microservices mesh. |
| **Google Ad Manager (GAM)** | Big Tech Enterprise | Free up to 90M impressions | **Not Recommended.** Conflicts with Harborline's privacy brand due to third-party user tracking requirements. |

---

## 3. Privacy-Aligned Contextual Targeting Engine

Harborline rejects third-party behavioral tracking pixels, cross-site cookies, and data brokers. Advertising is executed strictly using **Contextual Signals**:

```mermaid
flowchart LR
    PostContent["Post Context Signals<br/>(Hashtags, Category, Post Text)"] --> Matcher["harborline-ads Contextual Matcher"]
    GeoLocation["Coarse Location<br/>(Country / City Level)"] --> Matcher
    TimeContext["Time Context<br/>(Hour of Day, Day of Week)"] --> Matcher

    Matcher --> WinningAd["Targeted Privacy-Clean Creative"]
```

### Allowed vs. Prohibited Targeting Signals

| Signal Category | Permitted Privacy-Clean Signals | Prohibited Tracking Signals |
| :--- | :--- | :--- |
| **Content Signals** | Post Hashtags, Content Category (Tech, Fitness, Gaming, Cooking), Post Text. | Cross-site browsing history, third-party pixel tracking. |
| **Location Signals** | Country, Region/State, City (Coarse IP GeoIP). | Precise GPS coordinates, Bluetooth beacon tracking. |
| **Device Signals** | Client OS Type (iOS, Android, Web), Screen Resolution. | Device MAC address, IDFA / GAID advertising IDs. |
| **User Signals** | Account Age, Content Preferences (On-Platform Opt-In). | Personal Identity PII, cross-app tracking cookies. |

---

## 4. Microservice Architecture: `harborline-ads`

The `harborline-ads` microservice (`./harborline-ads`) inherits from `harborline-parent` (Java 25 / Spring Boot 4.x). It serves as the single ad engine entrypoint for the Harborline Platform across all roadmap phases.

### 4.1 Phase 1 Zero-Fill & Phase 2 AdButler gRPC-to-REST Proxy

In **Phase 1 (Launch)**, `harborline-ads` runs in **Zero-Fill Gateway** mode (`ZeroFillAdProvider`, returning `has_winner = false` in non-staging environments; `StagingAdProvider` serves a deterministic test pre-roll in staging). In **Phase 2 (Growth)**, `harborline-ads` adds an internal **proxy for AdButler**:

1. **gRPC Ingestion:** Downstream services (`harborline-api`, `harborline-feeds`) issue a gRPC `GetAdRequest` over the `ads.proto` interface.
2. **Outbound REST Translation:** `harborline-ads` maps the gRPC request into an HTTP REST call targeting the AdButler API (`https://api.adbutler.com/v1/placement/`).
3. **Protobuf Normalization:** `harborline-ads` converts the AdButler REST JSON response into the platform's standardized `AdResponse` gRPC message and returns it downstream.

| Sub-Component | Responsibility |
| :--- | :--- |
| **Zero-Fill Gateway (Phase 1)** | Return `has_winner = false` in production (`ZeroFillAdProvider`); deterministic test pre-roll in staging (`StagingAdProvider`). |
| **AdButler Proxy (Phase 2)** | Translate internal gRPC `GetAdRequest` to AdButler REST API and normalize ad creative response. |
| **Campaign Management (Phase 2/3)** | CRUD REST APIs for advertiser campaigns, ad sets, target budgets, and creative assets. |
| **Targeting Evaluator** | Match post contextual signals (hashtags, category, country) against active campaign criteria. |
| **Second-Price Auction Engine** | Score candidate campaigns, select winner, apply second-price clearing price formula in <50ms. |
| **Real-Time Budget Pacing** | Dynamic token bucket pacing; throttle campaigns approaching daily spend limits. |
| **Valkey In-Memory Frequency Capping** | Track per-user, per-campaign impression counts; exclude over-exposed ads. |
| **Impression & Click Verification** | Log verified 3-second+ ad views and clicks to Apache Kvrocks / Redpanda event streams. |
| **Anti-Fraud Bot Filtering** | Identify bot clicks, click farms, and invalid traffic before billing. |

---

## 5. Valkey In-Memory Hot-Path State & Data Schemas

For sub-50ms latency, all active campaign criteria, budget states, and frequency caps are cached in **Valkey 8.0**:

```mermaid
flowchart LR
    AdsService["harborline-ads Microservice"] --> IndexKey["ad:index:category:{category_name}"]
    AdsService --> CampaignKey["ad:campaign:{campaign_uuid}"]
    AdsService --> BudgetKey["ad:budget:{campaign_uuid}"]
    AdsService --> FreqKey["ad:freq:{user_hash}:{campaign_uuid}"]

    IndexKey & CampaignKey & BudgetKey & FreqKey --> Valkey["Valkey 8.0 In-Memory Cache"]
```

### 5.1 Valkey Key Structures

```redis
# 1. Category & Hashtag Index (Set of Active Campaign UUIDs)
SADD ad:index:category:tech "c8a91b22-4e5f-4a11-890a-112233445566"
SADD ad:index:hashtag:programming "c8a91b22-4e5f-4a11-890a-112233445566"

# 2. Campaign Metadata Hash
HSET ad:campaign:c8a91b22-4e5f-4a11-890a-112233445566 \
    bid_cpm "15.00" \
    floor_price "2.00" \
    daily_budget "500.00" \
    freq_cap_per_day "3" \
    creative_url "https://cdn.harborline.social/ads/sponsor_banner.mp4"

# 3. Daily Budget Spend Counter (String counter with 24h TTL)
INCRBYFLOAT ad:budget:2026-08-01:c8a91b22-4e5f-4a11-890a-112233445566 0.015

# 4. User Frequency Cap Counter (String counter with 24h TTL)
INCR ad:freq:2026-08-01:usr_hash_99a8b7:c8a91b22-4e5f-4a11-890a-112233445566
EXPIRE ad:freq:2026-08-01:usr_hash_99a8b7:c8a91b22-4e5f-4a11-890a-112233445566 86400
```

---

## 6. Second-Price Auction & Bidding Algorithm

### 6.1 Campaign Scoring Equation

When a user views a post, candidate campaigns matching the post's hashtags and category are scored using effective eCPM prediction:

$$\text{Score} = \text{Bid}_{\text{eCPM}} \times p(\text{CTR}) \times \text{PacingFactor}$$

- $\text{Bid}_{\text{eCPM}}$: Campaign target bid per 1,000 impressions ($10.00–$30.00+).
- $p(\text{CTR})$: Predicted click-through rate derived from `harborline-statistics` ML feature store.
- $\text{PacingFactor}$: Dynamic multiplier ($0.0 \le \text{PacingFactor} \le 1.0$) based on remaining daily budget.

### 6.2 Second-Price Clearing Price Formula

The winning campaign ($C_1$) pays the minimum bid required to clear above the runner-up campaign ($C_2$), bounded by the floor price:

$$P_{\text{clearing}} = \max\left( \text{Bid}_{C_2} + \$0.01, P_{\text{floor}} \right)$$

*Example:* If Winner $C_1$ bids $18.00 CPM, Runner-Up $C_2$ bids $12.50 CPM, and $P_{\text{floor}} = \$2.00$, $C_1$ wins and pays **$12.51 CPM** ($1.251 cents per impression).

---

## 7. Budget Pacing & Frequency Capping

### 7.1 Dynamic Probabilistic Pacing
To prevent a campaign from exhausting its $500 daily budget in the first hour of the day, `harborline-ads` computes a **Pacing Factor**:

$$\text{PacingFactor} = \min\left( 1.0, \frac{\text{Budget}_{\text{remaining}}}{\text{TargetRate} \times \text{Hours}_{\text{remaining}}} \right)$$

If spend velocity exceeds the target rate, candidate campaigns enter a probabilistic lottery (e.g. 40% skip probability) to smooth out impression delivery across 24 hours.

### 7.2 Frequency Capping
If a campaign specifies a cap of **3 impressions per user per day**, Valkey evaluates `ad:freq:{date}:{user_hash}:{campaign_id}`. If the value reaches 3, the campaign is excluded from the auction candidate pool for that user.

---

## 8. Anti-Fraud & Invalid Traffic Filtering

To protect advertisers and maintain platform integrity, `harborline-ads` filters invalid traffic before billing:

| Anti-Fraud Rule | Evaluation Logic | Action Taken |
| :--- | :--- | :--- |
| **Fast-Scroll Filter** | View duration <3.0 continuous seconds. | Impression discarded; $0 billed. |
| **Viewport Coverage** | Post container <50% visible in active viewport. | Impression discarded; $0 billed. |
| **IP Velocity Filter** | >20 ad requests per minute from single IP. | Flagged as bot cluster; IP blacklisted. |
| **Click Timing Filter** | Ad click occurs <0.5 seconds after impression. | Flagged as accidental/bot click; click voided. |

---

## 9. Event Stream Integration & Telemetry Data Flow

`harborline-ads` publishes real-time telemetry events to Apache Kvrocks streams (Phases 0–2) / Redpanda (Phases 3–4):

```
XADD stream:ads:impressions *
    auction_id      <uuid>
    campaign_id     <uuid>
    creative_id     <uuid>
    user_hash       <hash>
    clearing_price  12.51
    context         { hashtags: ["#tech"], category: "gaming" }
    served_at       "2026-08-01T11:50:00Z"

XADD stream:ads:clicks *
    auction_id      <uuid>
    campaign_id     <uuid>
    user_hash       <hash>
    time_to_click   3.2
    clicked_at      "2026-08-01T11:50:03Z"
```

### Downstream Consumer Microservices
1. **`harborline-statistics`:** Consumes streams to aggregate impression counts, CTRs, and feed ML model training data.
2. **`harborline-financial`:** Consumes streams to accumulate advertiser spend, process Stripe invoicing, and calculate the **55% Creator / 45% Platform split**.

---

## 10. API Contracts (`harborline-ads`)

### 10.1 `AdServiceGrpc.GetAd` (Internal Microservice gRPC Call)

Internal services (`harborline-api`, `harborline-feeds`, `harborline-podcasts`) communicate with `harborline-ads` via high-performance gRPC over port `9085` using the `ads.proto` contract:

**Protobuf Request (`GetAdRequest`):**
```protobuf
message GetAdRequest {
  string user_id = 1;
  bool is_subscriber = 2;
  string category = 3;
  repeated string hashtags = 4;
  string country = 5;
}
```

**Protobuf Response (`AdResponse`):**
```protobuf
message AdResponse {
  string auction_id = 1;
  bool has_winner = 2;
  double clearing_cpm = 3;
  AdCreative creative = 4;
}

message AdCreative {
  string creative_id = 1;
  string format = 2;
  string media_url = 3;
  string target_url = 4;
  string headline = 5;
  string sponsor_name = 6;
}
```

### 10.2 `GET /v1/ads/auction` (External REST / Debug Endpoint)

**Query Parameters:**
- `category`: String (e.g. `"tech"`)
- `hashtags`: List<String> (e.g. `["#programming", "#java"]`)
- `country`: String (e.g. `"US"`)
- `user_hash`: String (Anonymized user session identifier)

**Response `200 OK`:**
```json
{
  "auction_id": "9b1deb4d-3b7d-4142-9e12-001122334455",
  "has_winner": true,
  "clearing_cpm": 12.51,
  "creative": {
    "creative_id": "c7a8b9c0-1122-3344-5566-778899aabbcc",
    "format": "video_banner",
    "media_url": "https://cdn.harborline.social/ads/sponsor_banner.mp4",
    "target_url": "https://sponsor.com/deal",
    "headline": "Build Spring Boot Apps 10x Faster",
    "sponsor_name": "DevCorp"
  }
}
```

---

## 11. Financial Clearance, Net-30 Schedules & Stripe Integration

Advertising revenue flows through **two payment channels** with different clearance schedules:

```mermaid
flowchart TD
    AdTypes["Ad Revenue Channels"] --> Remnant["Remnant Ad Networks (Carbon Ads / Playwire)"]
    AdTypes --> Direct["Direct Brand Campaigns (AdButler / harborline-ads)"]

    Remnant --> Net30["Net-30 Payment Terms<br/>(Paid 30 days after month end via ACH wire)"]
    Net30 --> ReserveFloat["Fronted by 18-Day Cash Float Reserve"]

    Direct --> UpfrontInvoicing["Upfront Stripe Invoicing<br/>(Net-2 Instant Clearance)"]

    ReserveFloat & UpfrontInvoicing --> StripeConnect["Stripe Connect Transfer API<br/>(Disburses 55% Ad Share to Creator Bank)"]
```

1. **Remnant Networks (Carbon Ads / Playwire):** Operates on **Net-30 terms**. Remittances clear via ACH into Stripe Treasury. Harborline's **18-day cash float reserve** fronts weekly Net-12 Friday payouts to creators.
2. **Direct Brand Campaigns (AdButler / `harborline-ads` Portal):** Brands pay upfront via Stripe Invoicing. Funds clear in **2 business days**, requiring $0 float.
3. **Creator Payout (55% Share):** Payouts are disbursed automatically every Friday via **Stripe Connect Express**.

---

## 12. Ad Visibility Policy Matrix

| Ad Category | Free Tier Users | `Harborline+` Subscribers ($4.99/mo) | Policy Rationale |
| :--- | :--- | :--- | :--- |
| **Programmatic Network Ads** (Carbon Ads / AdButler) | **Visible in Feed** | **100% Filtered Out (Hidden)** | Subscribers pay $4.99/mo to filter out all network ads. |
| **Direct Brand Sponsored Posts** | **Visible in Feed** | **100% Filtered Out (Hidden)** | Network-served brand campaigns are suppressed for subscribers. |
| **Creator Organic Self-Promotion & Merch** | **Visible in Feed** | **Visible in Feed** | Creators retain the right to promote their own merch and direct sponsors. |
| **Tagged Product Cards & Shop Buttons** | **Interactive** | **Interactive** | Allows subscribers to purchase creator merchandise seamlessly. |
