# ereMaster Monetization & Creator Revenue — Design Document

> [!NOTE]
> This is the **unified master monetization design document** for the Alldare Platform. It defines the dual monetization model (Alldare+ subscriptions and privacy-first ads via Kevel/EthicalAds), the creator revenue sharing framework (55% Direct Ad Share + 55% Net Subscription Pool), view verification algorithms, Stripe Connect payout mechanics, cadences, and backend database schemas.

---

## 1. Executive Summary & Core Platform Framework

Alldare operates a balanced, privacy-aligned monetization ecosystem split into two consumer tiers and two creator payout channels:

```mermaid
flowchart TD
    UserTraffic["Platform User Base"] --> UserType{"User Subscription Status"}

    subgraph "Consumer Tier 1: Free Tier Users (Ad Supported)"
        UserType -->|"Free User"| AdImpressions["Ad Impressions Served<br/>(Kevel & EthicalAds Contextual)"]
        AdImpressions --> DirectAttribution["Direct Content Ad Revenue<br/>Tracked per Creator Post"]
        DirectAttribution --> DirectShare["55% Direct Ad Rev Share<br/>Paid to Post Creator"]
        DirectAttribution --> PlatformAdCut["45% Platform Operations Cut"]
    end

    subgraph "Consumer Tier 2: Alldare+ Subscribers ($4.99/mo Ad Free)"
        UserType -->|"Alldare+ Subscriber"| SubFee["$4.99/mo Subscription Fee"]
        SubFee --> NetSub["Net Sub Revenue Pool<br/>(After App Store / Stripe Fees)"]
        NetSub --> SubPool["55% Creator Subscription Pool"]
        NetSub --> PlatformSubCut["45% Platform Operations Cut"]
        SubPool --> SubDist["Proportional Payout Based on<br/>Subscriber Watch Time & Views"]
    end
```

---

## 2. Subscription Products & SaaS Tiers

Alldare offers two distinct subscription products tailored for consumers and professional content creators:

```mermaid
flowchart LR
    Subscribers["Platform Revenue Subscriptions"] --> Consumer["Alldare+ ($4.99/mo)<br/>Consumer Ad-Free Tier"]
    Subscribers --> CreatorPro["Alldare Creator Pro ($14.99/mo)<br/>SaaS Tool Suite for Creators & Brands"]
```

### 2.1 Consumer Tier: `Alldare+` ($4.99 / month)

- **Target Audience:** General consumers seeking a fast, ad-free social experience.
- **Pricing:** **$4.99 / month** (or **$49.99 / year**).
- **Unit Economics:** At $4.99/mo, a single subscriber produces **3× to 8× more gross revenue** than an ad-supported free user (~$0.60–$1.50/mo in ad impressions).
- **Perks Included:**
  1. 100% Ad-Free Feed Experience across Web, Android, and iOS.
  2. Exclusive Subscriber Profile Badge & Custom App Themes.
  3. Extended Video Upload Length & High-Bitrate Playback.
  4. **Encrypted Cloud Vault Backups & Extended Storage:** Detailed in Section 2.1.1 below.

#### 2.1.1 Deep-Dive: Zero-Knowledge E2EE & Encrypted Vault Storage

In Alldare's Signal Protocol End-to-End Encrypted (E2EE) messaging architecture (`docs/e2ee_messaging_design.md`), the server acts as a **zero-knowledge encrypted relay**:

- **No Plaintext on Server:** The server stores **0 bytes of plain-text message history**. Messages are encrypted locally on the sender's device and can only be decrypted by the recipient's private key.
- **Immediate Relay Deletion:** As soon as an encrypted message ciphertext is delivered to the recipient device, it is **deleted permanently** from server memory and Redis queues.
- **Equal Network Relay Priority:** **All E2EE messages (free and paid tiers) receive identical, equal priority.** Message relay dispatch occurs over the same unified high-speed stream (`stream:messaging:events`) without artificial tier throttling.
- **Zero-Knowledge Client Backups:** For `Alldare+` subscribers, chat history is backed up by creating an encrypted database archive **locally on the user's phone** (encrypted with AES-256-GCM using a key derived from the user's master passphrase) before uploading to DigitalOcean Spaces. The server has **zero keys** to read or decrypt the backup.

| Messaging Capability | Free Tier Users | `Alldare+` Subscribers |
| :--- | :--- | :--- |
| **Server Plain-Text Storage** | **0 Bytes** (Zero-Knowledge Relay) | **0 Bytes** (Zero-Knowledge Relay) |
| **Relay Queue Priority** | **Equal Priority** (Unified `stream:messaging:events`) | **Equal Priority** (Unified `stream:messaging:events`) |
| **Offline Ciphertext Buffer** | 30-day max TTL for undelivered encrypted blobs. | **Indefinite Buffer:** Undelivered encrypted blobs held until device reconnects. |
| **E2EE Media Attachment Quota** | 50 MB total encrypted attachment storage (max 25 MB/file). | **10 GB Encrypted Attachment Storage** (send files/videos up to 2 GB per attachment). |
| **Encrypted Vault Backups** | Local device backups only. | **Zero-Knowledge Cloud Vault:** Automated client-side encrypted chat database backups saved to DigitalOcean Spaces. |

---

### 2.2 Creator SaaS Tier: `Alldare Creator Pro` ($14.99 / month)

- **Target Audience:** Full-time creators, podcasters, digital brands, media agencies, and influencers.
- **Pricing:** **$14.99 / month** (or **$149.99 / year** — 17% annual discount).
- **Value Proposition:** High-margin B2B/Prosumer SaaS revenue for Alldare while equipping creators with enterprise analytics, pro media tooling, team management, and brand deal matching.

#### Feature Suite Matrix (`Alldare Creator Pro`):


| Feature Category        | Capability / Tool                                                                                                                                       | Technical Backing Service         |
| :---------------------- | :------------------------------------------------------------------------------------------------------------------------------------------------------ | :-------------------------------- |
| **Advanced Telemetry**  | **Deep Audience Analytics:** Real-time viewer demographics (country, city, device, language), retention curves, and second-by-second drop-off heatmaps. | `alldare-statistics` + ClickHouse |
|                         | **Best Time to Post Engine:** Inferred peak active follower hours.                                                                                      | ClickHouse aggregation            |
| **Pro Media Suite**     | **4K 60fps & HDR Ingestion:** Priority GPU transcoding queue in S3/Spaces.                                                                              | `alldare-media` + DO Spaces       |
|                         | **Thumbnail Studio:** Custom thumbnail upload & A/B thumbnail testing.                                                                                  | `alldare-media`                   |
|                         | **Long-Form Video:** Up to 3 hours per post (vs. 10 mins for standard accounts).                                                                        | `alldare-media`                   |
|                         | **AI Captioning:** Auto-generated closed captions & multi-language subtitles.                                                                           | `alldare-media` worker            |
| **Business & Workflow** | **Multi-User Team Access:** Grant manager/editor seats without sharing credentials.                                                                     | `alldare-profiles` RBAC           |
|                         | **Brand Deal Marketplace:** Direct listing in Kevel sponsor catalog for direct brand campaigns.                                                         | `alldare-financial` + Kevel API   |
|                         | **Accelerated Payouts:** Reduced $10.00 minimum payout threshold.                                                                                       | `alldare-financial`               |
|                         | **Custom Link Tree:** Embedded custom link tree & external shop integration on profile.                                                                 | `alldare-profiles`                |

---

## 3. Privacy-Aligned Ad Network Infrastructure

Alldare rejects third-party behavioral tracking pixels, cross-site cookies, and data brokers. Advertising is executed strictly using **Contextual Signals**:

```mermaid
flowchart TD
    Slot["User Scrolls to Ad Slot in Feed"] --> CheckSub{"Is User Alldare+ Subscriber?"}
    CheckSub -->|"Yes"| Skip["Skip Ad Slot (Zero Ads)"]
    CheckSub -->|"No"| DirectAuction["1. Query Kevel Decision API<br/>(Alldare Direct Brand Campaigns)"]

    DirectAuction --> Result{"Kevel Decision Result"}
    Result -->|"Winning Direct Ad ($10–$30 CPM)"| RenderDirect["Render Native Direct Ad Card"]
    Result -->|"No Direct Fill"| Fallback["2. Query EthicalAds API<br/>(Privacy Remnant Network)"]

    Fallback --> EthResult{"EthicalAds Result"}
    EthResult -->|"Contextual Ad ($1.50–$3.00 CPM)"| RenderEth["Render Native Ethical Ad Card"]
    EthResult -->|"No Fill"| Collapse["Collapse Ad Slot"]
```

### 3.1 Primary Ad Infrastructure: Kevel (Direct Brand Sales)

- **Role:** API-first ad decision engine powering Alldare's direct sales network.
- **CPM Target:** **$10.00 – $30.00+ CPM**.
- **Privacy Standard:** Requests send only coarse geolocation (`country/region`) and content hashtags (`["#basketball", "#tech"]`). Zero user PII or persistent tracking IDs are shared.

### 3.2 Fallback Ad Network: EthicalAds (Remnant Contextual Fill)

- **Role:** Privacy-respecting ad network providing developer and tech advertisers.
- **CPM Target:** **$1.50 – $3.00 CPM**.
- **Privacy Standard:** 100% contextual matching. Zero cookies, zero device fingerprinting, zero user tracking.

---

### 3.3 Ad Infrastructure Alternatives & Recommendation Matrix


| Ad Infrastructure Provider                 | Architecture Type        | Monthly SaaS Cost                           | Evaluation & Strategic Recommendation                                                                                                                                         |
| :----------------------------------------- | :----------------------- | :------------------------------------------ | :---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **AdButler (Recommended Launch SaaS)**     | Commercial REST API SaaS | **$149 / month** (Up to 1M impressions)     | **Recommended Launch SaaS Provider.** 40–70% cheaper than Kevel ($250–$500/mo). Fast JSON decision API with native feed ad support.                                         |
| **Custom In-House Engine (`alldare-ads`)** | Native Microservice      | **$0 SaaS Fees**                            | **Recommended Long-Term Target (Phase 3).** Replaces all third-party ad server SaaS fees with a native second-price auction in DragonflyDB (see `docs/ad_auction_design.md`). |
| **EthicalAds (Recommended Remnant Fill)**  | Contextual Ad Network    | **$0 / month** (Pays Alldare 70% rev-share) | **Recommended Remnant Network.** Fills unsold ad slots with privacy-clean contextual ads ($1.50–$3.00 CPM).                                                                  |
| **Kevel (Adzerk)**                         | Commercial REST API SaaS | $250 – $500+ / month                       | Viable SaaS alternative to AdButler, but has a higher starter tier price.                                                                                                     |
| **Revive Adserver**                        | Open-Source Self-Hosted  | $0 / month (PHP/MySQL)                      | Requires separate PHP server maintenance; less ideal for Java microservices mesh.                                                                                             |
| **Google Ad Manager (GAM)**                | Big Tech Enterprise      | Free up to 90M impressions                  | **Not Recommended.** Conflicts with Alldare's privacy brand due to heavy third-party user tracking.                                                                           |

---

## 4. Creator Revenue & Monetization Engine

Creators earn money through two distinct channels:

### 4.1 Channel 1: Direct Ad Revenue Sharing (55% Creator Cut)

When ads are served alongside or within a creator's posts, the ad revenue is **directly attributed** to that specific creator. High-CPM niches (e.g. tech, finance, lifestyle) earn higher ad rates directly for the creator.

$$
\text{Earnings}_{ad, i} = 0.55 \times \sum_{p \in P_i} \text{AdRevenue}(p)
$$

- **Creator Share:** **55%** of gross ad revenue generated by their posts (matching the YouTube partner benchmark).
- **Platform Share:** **45%** for hosting, video streaming, CDN, and infrastructure costs.

### 4.3 Channel 3: Original Audio Monetization & Derivative Sound Revenue Splitting

Alldare empowers musicians, podcasters, voice actors, and creators to monetize original audio tracks and sound bytes. When other users create posts using a creator's original audio track, the generated revenue is **automatically split between the post creator and the original audio author**.

```mermaid
flowchart TD
    PostWithAudio["Post B (Video Creator) Uses Original Sound from Creator A"] --> RevGenerated["Post B Generates $100 Gross Ad/Sub Revenue"]
    RevGenerated --> SplitCalculation{"Revenue Split Engine"}

    SplitCalculation -->|"35% Visual Share"| VideoCreator["Visual Post Creator B: $35.00"]
    SplitCalculation -->|"20% Audio Share"| AudioAuthor["Original Audio Author A: $20.00"]
    SplitCalculation -->|"45% Platform Share"| PlatformCut["Alldare Platform Cut: $45.00"]
```

#### Derivative Audio Revenue Split Formula:

$$\text{Earnings}_{\text{video creator}} = 0.35 \times \text{GrossRevenue}(p)$$

$$\text{Earnings}_{\text{audio author}} = 0.20 \times \text{GrossRevenue}(p)$$

- **Visual Content Creator Share (35%):** Awarded to the creator who produced the video, animation, or visual post.
- **Original Audio Author Share (20%):** Awarded to the original author of the sound track, song, or voice clip.
- **Combined Creator Share:** **55%** total creator payout pool (maintaining the platform's 55/45 macro split).
- **Platform Share (45%):** Retained by Alldare for media encoding, audio fingerprinting, S3 storage, and CDN distribution.

---

## 5. View Verification & Anti-Fraud Engine (`alldare-statistics`)

To prevent bot networks, click farms, and rapid loop scrolling from diluting payouts:


| Verification Metric   | Required Rule                                                    | Invalid Event Action             |
| :-------------------- | :--------------------------------------------------------------- | :------------------------------- |
| **Watch Duration**    | Minimum**3.0 continuous seconds** of playback/viewing.           | Discarded (Fast scroll past).    |
| **Viewport Coverage** | Minimum**50% of post container** visible in active viewport.     | Discarded (Off-screen playback). |
| **Deduplication**     | Maximum**1 view per unique user IP/hash per 24 hours** per post. | Deduplicated to 1 count.         |
| **Bot Detection**     | User-agent, IP velocity, and datacenter IP filters.              | Excluded from earnings.          |

---

## 6. Creator Payout Cadences & Schedule Mechanics (`alldare-financial`)

Alldare supports flexible payout cadences (**Weekly** or **Bi-Monthly**), using a **Rolling 5-Day Fraud Detection & Ad Clearing Buffer**:

```mermaid
flowchart LR
    Phase1["Days 1–7<br/>Content Engagement & Ad Tracking"] --> Phase2["Days 8–12<br/>5-Day Fraud Reconciliation & Ad Clearing"]
    Phase2 --> Phase3["Day 13 (Friday)<br/>Automated Payout via Stripe Connect"]
```

### 6.1 Cadence Comparison & Decision Matrix


| Dimension                 | **Weekly Cadence (Recommended)**           | **Bi-Monthly Cadence (1st & 15th)** | **Monthly Cadence (Legacy)**    |
| :------------------------ | :----------------------------------------- | :---------------------------------- | :------------------------------ |
| **Window Duration**       | Rolling 7-Day Window (Mon – Sun)          | 1st–15th & 16th–End of Month      | 1st to Last day of month        |
| **Reconciliation Buffer** | 5 Days (Days 8–12)                        | 5 Days (16th–20th / 1st–5th)      | 5 Days (1st–5th of next month) |
| **Disbursement Date**     | **Every Friday** (Day 13)                  | **21st & 6th** of every month       | **10th** of following month     |
| **Creator Retention**     | **Industry-leading competitive advantage** | **Very High**                       | Standard (YouTube benchmark)    |
| **Fraud Exposure**        | **Capped at 7 Days**                       | Capped at 15 Days                   | Up to 30 Days                   |
| **Minimum Payout**        | **$25.00**                                 | **$25.00**                          | $50.00                          |

### 6.2 Working Capital Float Calculation

Because external ad networks (EthicalAds) settle payouts on Net-30 terms while Alldare pays creators weekly (Net-12), Alldare fronts an 18-day gap ($\frac{18 \text{ days}}{7 \text{ days}} = 2.57 \text{ weekly cycles}$):

$$
\text{Required Cash Float} = \text{Active Creators } (N) \times \text{Avg Weekly Payout } (E) \times \mathbf{2.57}
$$

- **10 Creators:** ~$1,927 float required.
- **50 Creators:** ~$9,637 float required.
- *Note:* Alldare+ Subscription revenue and Kevel direct ads require **$0 float** (clears into bank account in 2 days).

---

## 7. PostgreSQL Data Model (`alldare-financial`)

```sql
-- Creator Monetization Enrollment Accounts
CREATE TABLE creator_accounts (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    profile_id              UUID NOT NULL UNIQUE,          -- ref to alldare-profiles
    stripe_account_id       VARCHAR(100),                  -- Stripe Connect ID (acct_...)
    status                  VARCHAR(20) NOT NULL DEFAULT 'pending_kyc'
                            CHECK (status IN ('pending_kyc','active','suspended','rejected')),
    payout_currency         VARCHAR(3) NOT NULL DEFAULT 'USD',
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Revenue Cycles & Subscription Pool Snapshots
CREATE TABLE monthly_revenue_cycles (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    billing_period          DATE NOT NULL UNIQUE,          -- e.g. 2026-07-01
    gross_ad_revenue        NUMERIC(12,4) NOT NULL,
    gross_sub_revenue       NUMERIC(12,4) NOT NULL,
    net_sub_revenue         NUMERIC(12,4) NOT NULL,
    sub_pool_amount         NUMERIC(12,4) NOT NULL,        -- 55% of net_sub_revenue
    total_subscriber_views  BIGINT NOT NULL,
    subscriber_view_rate    NUMERIC(8,4) NOT NULL,         -- pool per subscriber view
    status                  VARCHAR(20) NOT NULL DEFAULT 'calculating'
                            CHECK (status IN ('calculating','finalized','disbursed')),
    finalized_at            TIMESTAMPTZ
);

-- Original Audio Tracks & Fingerprints
CREATE TABLE audio_tracks (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    original_post_id        UUID NOT NULL,                 -- ref to alldare-posts
    author_profile_id       UUID NOT NULL,                 -- ref to alldare-profiles
    title                   VARCHAR(255) NOT NULL,
    fingerprint_hash        VARCHAR(128) NOT NULL,
    usage_count             BIGINT NOT NULL DEFAULT 0,
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Individual Creator Earnings Breakdown per Cycle
CREATE TABLE creator_cycle_earnings (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    creator_account_id      UUID NOT NULL REFERENCES creator_accounts(id),
    cycle_id                UUID NOT NULL REFERENCES monthly_revenue_cycles(id),
    direct_ad_revenue       NUMERIC(12,4) NOT NULL DEFAULT 0.0000, -- gross ad rev on posts
    creator_ad_share        NUMERIC(12,4) NOT NULL DEFAULT 0.0000, -- 55% direct or 35% visual
    audio_royalty_share     NUMERIC(12,4) NOT NULL DEFAULT 0.0000, -- 20% audio author share
    subscriber_views        BIGINT NOT NULL DEFAULT 0,
    creator_sub_share       NUMERIC(12,4) NOT NULL DEFAULT 0.0000, -- sub pool payout
    total_earnings          NUMERIC(12,4) NOT NULL DEFAULT 0.0000, -- ad_share + audio_share + sub_share
    stripe_transfer_id      VARCHAR(100),
    status                  VARCHAR(20) NOT NULL DEFAULT 'pending'
                            CHECK (status IN ('pending','processing','paid','failed','rolled_over')),
    paid_at                 TIMESTAMPTZ
);

CREATE INDEX idx_earnings_creator ON creator_cycle_earnings(creator_account_id, cycle_id);
CREATE INDEX idx_audio_author ON audio_tracks(author_profile_id);
```

---

## 8. Non-Creator "Viral Escrow" & Retroactive Monetization System

### 8.1 The Problem on Traditional Platforms

On legacy platforms (TikTok, YouTube), if a standard non-monetized user posts a video that goes viral, all ad revenue generated *before* they apply and get approved is kept 100% by the platform. The user makes $0 off their viral moment unless they were already enrolled in advance.

---

### 8.2 Alldare's "Retroactive Viral Escrow" Solution

Alldare solves this with an **Automated Retroactive Viral Escrow Engine**:

```mermaid
flowchart TD
    ViralPost["Non-Creator Posts Content"] --> Engagement["Post Crosses Viral Threshold<br/>(e.g., 10,000 Verified Views / $25+ Ad Rev)"]
    Engagement --> Escrow["1. System Tracks Earnings into<br/>Retroactive Escrow Account"]
    Escrow --> PushNotif["2. Send Instant Push Notification:<br/>'🔥 Your post is viral! You earned $450.00'"]

    PushNotif --> UserChoice{"User Action (60-Day Window)"}
    UserChoice -->|"Completes 2-min Setup (Stripe)"| Release["3. Immediate Escrow Release<br/>Disbursed on Next Cycle!"]
    UserChoice -->|"Ignores Notification (>60 Days)"| Expire["4. Unclaimed Escrow Expired<br/>Rolled into Creator Pool"]
```

---

### 8.3 System Mechanics & User Experience

1. **Automatic Escrow Activation:**
   When any post created by a non-monetized user reaches **10,000 verified views** or generates **$25.00+ in direct ad revenue**, `alldare-statistics` automatically starts accruing their 55% direct ad revenue share into an **Escrow Ledger Account**.
2. **Viral Push Notification:**
   The user receives an in-app system notification and push notification:
   > *"🔥 **Your post is going viral!** You've already earned **$142.50**. Tap here to link your bank account and claim your payout!"*
   >
3. **60-Day Claim Window:**
   The user has a **60-day window** to complete the 2-minute Stripe Connect Express onboarding flow.
4. **Retroactive Disbursement:**
   Upon successful Stripe onboarding, **100% of the accumulated escrow balance** is released and disbursed on the very next payout cycle.
5. **Expired Fund Recirculation:**
   If the user fails to claim their funds after 60 days, the unclaimed escrow is rolled into the general Creator Subscription Pool, enriching active platform creators.

---

### 8.4 Database Schema Additions (`alldare-financial`)

```sql
-- Non-Creator Viral Escrow Balances
CREATE TABLE viral_escrow_balances (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    profile_id              UUID NOT NULL UNIQUE,          -- ref to alldare-profiles
    accumulated_amount      NUMERIC(12,4) NOT NULL DEFAULT 0.0000,
    first_viral_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    expires_at              TIMESTAMPTZ NOT NULL DEFAULT (NOW() + INTERVAL '60 days'),
    status                  VARCHAR(20) NOT NULL DEFAULT 'accruing'
                            CHECK (status IN ('accruing','claimed','expired')),
    claimed_at              TIMESTAMPTZ,
    creator_account_id      UUID REFERENCES creator_accounts(id)
);

CREATE INDEX idx_escrow_profile ON viral_escrow_balances(profile_id, status);
```

---

## 9. Dedicated E-Commerce Microservice (`alldare-commerce`)

E-Commerce functionality is decoupled into a dedicated microservice: **`alldare-commerce`**. It supports a **Dual E-Commerce Operating Model**: syncing with creators' external stores (Shopify, WooCommerce, Gumroad) OR providing a native out-of-the-box storefront powered by an off-the-shelf headless engine (**MedusaJS**).

```mermaid
flowchart TD
    Creator["Creator Onboarding"] --> StrategyChoice{"Creator E-Commerce Setup"}

    subgraph "Model A: External Store Synchronization & Order Routing"
        StrategyChoice -->|"Existing Store"| ExtStore["External Store (Shopify / WooCommerce / Gumroad)"]
        ExtStore --> SyncCatalog["1. Sync Products & Live Inventory via Webhooks"]
        SyncCatalog --> InAppPurchaseA["2. Customer Buys in Alldare Feed"]
        InAppPurchaseA --> RouteOrder["3. Route Order API to External Store for Fulfillment"]
    end

    subgraph "Model B: Native Platform Storefront (MedusaJS)"
        StrategyChoice -->|"No Existing Store"| NativeMedusa["Alldare Native Storefront (MedusaJS Engine)"]
        NativeMedusa --> DigitalDeliv["Digital File Downloads (via alldare-media)"]
        NativeMedusa --> PrintMerch["On-Demand Merch Fulfillment (Printful API)"]
        DigitalDeliv & PrintMerch --> InAppPurchaseB["Customer Buys in Alldare Feed"]
    end

    InAppPurchaseA & InAppPurchaseB --> FinancialStream["Emit Redis Event stream:commerce:orders"]
    FinancialStream --> FIN["alldare-financial (95% Creator / 5% Platform Split)"]
```

---

### 9.1 Dual Operating Model Specifications

#### Model A: External Store Synchronization & Automated Order Routing
For established creators with existing e-commerce infrastructure (Shopify, WooCommerce, BigCommerce, Gumroad):
1. **Catalog & Inventory Sync:** `alldare-commerce` subscribes to external store webhooks (`product.updated`, `inventory.level_changed`) to maintain real-time inventory levels and price parity on Alldare.
2. **Automated Order Routing:** When a customer completes checkout on Alldare, `alldare-commerce` calls the creator's external API (`POST /admin/api/orders.json` on Shopify) to place the order directly into the creator's existing store dashboard, allowing their existing fulfillment team/warehouse to ship the product without changing their workflow.
3. **Live Stock Verification:** Before displaying "Buy Now" on in-feed product cards, `alldare-commerce` performs a lightweight live stock check to prevent overselling out-of-stock items.

#### Model B: Native Platform Storefront (Powered by MedusaJS)
For creators without an existing online store, `alldare-commerce` runs a containerized **MedusaJS (Node.js/PostgreSQL)** headless e-commerce instance:
1. **Digital Downloads:** Instant automated download delivery of ebooks, video courses, LUTs, and audio presets (stored securely in `alldare-media` S3 storage with temporary pre-signed download tokens).
2. **On-Demand Merch Fulfillment:** Direct API integration with print-on-demand services (Printful, Gelato) so t-shirts, hoodies, and stickers are printed and shipped automatically upon purchase.
3. **Services & Bookings:** 1-on-1 consultations and custom video shoutout requests.

---

### 9.2 Off-the-Shelf Headless E-Commerce Evaluation Matrix

| Headless E-Commerce Solution | Architecture & Tech Stack | Licensing & Hosting | Evaluation & Suitability for Alldare |
| :--- | :--- | :--- | :--- |
| **MedusaJS (Recommended Native Engine)** | **Node.js / TypeScript + PostgreSQL + Redis.** 100% Headless API-first architecture. | Open-Source (MIT). Self-hosted in container stack. | **Recommended Native Engine for Model B.** Native multi-vendor support, digital file delivery, out-of-the-box Stripe webhooks, and native Redis event publishing. |
| **Shopify / WooCommerce APIs (Recommended Bridge)** | **Shopify Storefront GraphQL API & WooCommerce REST API.** | External SaaS / Webhook Bridge. | **Recommended External Bridge for Model A.** Allows creators to keep their existing fulfillment workflows while selling natively inside Alldare. |
| **Saleor E-Commerce** | **Python / Django + PostgreSQL + GraphQL API.** High-performance headless engine. | Open-Source (BSD-3). Self-hosted or Cloud. | **Strong Alternative.** Ultra-fast GraphQL API for Angular Web and KMP Mobile clients. |
| **Custom Java Spring Boot** | Custom Spring Boot 4.x / Java 25 microservice. | In-House Codebase. | High engineering overhead compared to leveraging MedusaJS/Shopify APIs. |

---

### 9.3 Event-Driven Financial Integration (`stream:commerce:orders`)

When an order is completed (via either Model A or Model B), `alldare-commerce` emits a Redis Stream event:

```
XADD stream:commerce:orders *
    order_id            <uuid>
    creator_account_id  <uuid>
    customer_profile_id <uuid>
    product_id          <uuid>
    fulfillment_mode    "external_shopify"   # external_shopify | native_digital | native_pod
    gross_amount        49.99
    currency            "USD"
    payment_processor   "stripe"
    transaction_ref     "ch_3M0000000000000000"
    completed_at        "2026-07-31T09:17:41Z"
```

#### Consumer Worker (`alldare-financial`):
Upon receiving `stream:commerce:orders`, `alldare-financial`:
1. Calculates the **95% Creator Share** ($47.49) and **5% Platform Transaction Fee** ($2.50).
2. Updates `creator_accounts.accumulated_balance` in PostgreSQL.
3. Schedules automatic payout disbursement on the next weekly/bi-monthly payout cycle via Stripe Connect.

---

### 9.3 In-Content Creator Advertising & Product Tagging

Creators can incorporate self-promotions, sponsored products, and merchandise tags directly into their content:

1. **Interactive Post Product Cards:** Creators attach product stickers/tags to their posts. An interactive **"Shop Product"** or **"View Sponsor"** card renders directly below the post media.
2. **Organic In-Video Promotion:** Creators can talk about their products or sponsors inside their videos.
3. **Direct Profile Storefront Tab:** A dedicated **"Shop"** tab appears on the creator's profile (`alldare-profiles`), showcasing their product catalog.

---

### 9.4 Policy Alignment with `Alldare+` Subscribers

| Ad / Promotion Type | Free Tier Users | `Alldare+` Subscribers ($4.99/mo) | Rationale |
| :--- | :--- | :--- | :--- |
| **Third-Party Programmatic Ads** (Kevel / EthicalAds) | **Visible in Feed** | **100% Filtered Out (Hidden)** | Subscribers pay $4.99/mo to skip network advertising. |
| **Creator Organic Self-Promotion & Merch** | **Visible in Feed** | **Visible in Feed** | Creators retain the right to promote their own products, merch, and direct sponsors to their audience. |
| **Tagged Product Cards & Shop Buttons** | **Visible & Interactive** | **Visible & Interactive** | Allows `Alldare+` subscribers to purchase creator products seamlessly. |

---

### 9.5 Database Schemas (`alldare-commerce` & `alldare-financial`)

```sql
-- Database Schema for alldare-commerce
CREATE TABLE commerce_products (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    creator_profile_id      UUID NOT NULL,                 -- ref to alldare-profiles
    title                   VARCHAR(255) NOT NULL,
    description             TEXT,
    price                   NUMERIC(10,2) NOT NULL,
    currency                VARCHAR(3) NOT NULL DEFAULT 'USD',
    product_type            VARCHAR(30) NOT NULL DEFAULT 'digital'
                            CHECK (product_type IN ('digital','physical','service','external')),
    external_url            VARCHAR(500),                  -- e.g. Shopify/Gumroad link
    digital_asset_id        UUID,                          -- Digital file download (ref to alldare-media)
    status                  VARCHAR(20) NOT NULL DEFAULT 'active'
                            CHECK (status IN ('active','archived','out_of_stock')),
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Database Schema for alldare-financial (Commerce Ledger Events)
CREATE TABLE commerce_order_ledgers (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    order_id                UUID NOT NULL UNIQUE,          -- ref to alldare-commerce order
    creator_account_id      UUID NOT NULL REFERENCES creator_accounts(id),
    gross_amount            NUMERIC(12,4) NOT NULL,
    creator_share           NUMERIC(12,4) NOT NULL,        -- 95% of gross_amount
    platform_fee            NUMERIC(12,4) NOT NULL,        -- 5% of gross_amount
    stripe_charge_id        VARCHAR(100),
    status                  VARCHAR(20) NOT NULL DEFAULT 'settled'
                            CHECK (status IN ('pending','settled','refunded')),
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_products_creator ON commerce_products(creator_profile_id, status);
CREATE INDEX idx_commerce_ledger_creator ON commerce_order_ledgers(creator_account_id, status);
```

