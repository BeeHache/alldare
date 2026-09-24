# Master Monetization & Creator Revenue — Design Document

> [!NOTE]
> This is the **unified master monetization design document** for the Alldare Platform. It defines the dual monetization model (Alldare+ subscriptions and privacy-first ads via AdButler/Contextual Ad Networks), the creator revenue sharing framework (55% Direct Ad Share + 55% Net Subscription Pool), view verification algorithms, Stripe Connect payout mechanics, cadences, and backend database schemas.

---

## 1. Executive Summary & Core Platform Framework

Alldare operates a balanced, privacy-aligned monetization ecosystem split into two consumer tiers and two creator payout channels:

```mermaid
flowchart TD
    UserTraffic["Platform User Base"] --> UserType{"User Subscription Status"}

    subgraph "Consumer Tier 1: Free Tier Users (Ad Supported)"
        UserType -->|"Free User"| AdImpressions["Ad Impressions Served<br/>(AdButler & Contextual Networks)"]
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
    Subscribers --> CreatorGrowth["Creator Growth ($7.99/mo)<br/>Emerging Podcaster & Creator Suite"]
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

#### 2.1.1 Deep-Dive: Zero-Knowledge E2EE & Encrypted Vault Storage (Monetization Boundary Rationale)

> **Monetization Rationale & Policy Alignment:**  
> This section is included in the Monetization Design Document to establish the precise boundary between **free messaging capabilities** and **monetized subscriber perks** for `Alldare+` ($4.99/mo). Specifically, it enforces that subscribers are paying for **cloud vault storage and 10 GB media quotas**, while preserving strict **equal network relay priority** across all users.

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

### 2.2 Creator SaaS Tier: `Creator Growth` ($7.99 / month)

- **Target Audience:** Emerging creators, podcasters, and media producers expanding beyond initial limits.
- **Pricing:** **$7.99 / month** (or **$79.99 / year** — 17% annual discount).
- **Value Proposition:** An accessible stepping stone between Free and Creator Pro, offering elevated media capacity, multiple podcast shows, and priority transcoding.
- **Key Allocation & Limits:**
  - **Storage Allocation:** **25 GB** high-speed storage quota (`26,843,545,600` bytes).
  - **Podcast Syndication:** Up to **5 Active Podcast Shows** with open RSS 2.0 / iTunes vodcast syndication.
  - **Upload Duration:** Up to 60 minutes per video post.
  - **Analytics:** Standard show & episode listener breakdown with geographical metrics.

---

### 2.3 Creator SaaS Tier: `Alldare Creator Pro` ($14.99 / month)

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

Alldare rejects third-party behavioral tracking pixels, cross-site cookies, and data brokers. Advertising is executed strictly using **Contextual Signals** (hashtags, content categories, coarse location) `[1]`.

> [!NOTE]
> Detailed ad architecture, auction mechanics, AdButler SaaS integrations, and the native `alldare-ads` microservice specification are documented in **[`docs/ads_design.md`](file:///home/ben/Projects/alldare/docs/ads_design.md)**.

### 3.1 Macro Ad Architecture Summary

```mermaid
flowchart TD
    Slot["User Scrolls to Ad Slot in Feed"] --> CheckSub{"Is User Alldare+ Subscriber?"}
    CheckSub -->|"Yes ($4.99/mo)"| Skip["Skip Ad Slot (Zero Ads)"]
    CheckSub -->|"No (Free Tier)"| DirectAuction["1. Query Ad Server / Auction Engine<br/>(AdButler / alldare-ads)"]

    DirectAuction --> Result{"Direct Ad Result"}
    Result -->|"Winning Direct Ad ($10–$30 CPM)"| RenderDirect["Render Native Direct Ad Card"]
    Result -->|"No Direct Fill"| Fallback["2. Query Carbon Ads API<br/>(Privacy Remnant Network)"]

    Fallback --> EthResult{"Carbon Ads Result"}
    EthResult -->|"Contextual Ad ($2.00–$6.00 CPM)"| RenderEth["Render Native Carbon Ad Card"]
    EthResult -->|"No Fill"| Collapse["Collapse Ad Slot"]
```

### 3.2 Key Ad Infrastructure Components (3-Phase Roadmap)
- **Phase 1 (Launch Partner — AdButler REST Proxy):** Operates `alldare-ads` as an AdButler REST API proxy ($149/mo SaaS fee), serving direct brand campaigns ($10.00–$30.00+ CPM) with a self-serve Advertiser Portal.
- **Phase 2 (Growth Remnant Fill):** Introduces Carbon Ads, Playwire, and Ezoic for backup contextual remnant fill ($2.00–$6.00 CPM).
- **Phase 3 (Native Engine — `alldare-ads`):** Replaces third-party ad server SaaS fees with a native second-price auction running in DragonflyDB C++20.
- **Revenue Split:** **55% to Content Creator**, **45% to Alldare Platform**.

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

---

### 4.2 Channel 2: Creator Subscription Pool Revenue Sharing (55% Net Sub Pool)

For `Alldare+` subscribers ($4.99/mo) who view content completely ad-free, 55% of net subscription fees fund a **Creator Subscription Pool**.

#### 1. Creator Subscription Pool Size Formula ($S_{\text{pool}}$):
$$S_{\text{pool}} = 0.55 \times N_{\text{subs}} \times P_{\text{sub}} \times (1 - m)$$
- Where $N_{\text{subs}}$ is the total active `Alldare+` subscriber count.
- $P_{\text{sub}} = \$4.99$ monthly subscription price.
- $m = 0.035$ blended Stripe card processing fee rate.
- Yields a net pool allocation of **~$2.57 per subscriber per month** distributed directly to creators based on subscriber watch time.

#### 2. Subscription Pool Revenue Component per Post ($R_{\text{sub\_pool}}$):
$$R_{\text{sub\_pool}} = S_{\text{pool}} \times \left( \frac{T_{\text{post\_sub}}}{\sum T_{\text{platform\_sub}}} \right)$$
- Where $T_{\text{post\_sub}}$ is the total watch time spent by `Alldare+` subscribers on a specific post.
- $\sum T_{\text{platform\_sub}}$ is the aggregate watch time spent by subscribers across all platform posts during the billing period.

---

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

### 4.4 Comprehensive Individual Post Revenue & Payout Formulas

The total gross revenue earned by a single post ($R_{\text{post}}$) combines its **Ad Impression Revenue** ($R_{\text{ads}}$ from free-tier views) and its **Subscription Pool Allocation** ($R_{\text{sub\_pool}}$ from ad-free `Alldare+` subscriber watch time):

$$R_{\text{post}} = R_{\text{ads}} + R_{\text{sub\_pool}}$$

#### 1. Ad Impression Revenue Component ($R_{\text{ads}}$):
$$R_{\text{ads}} = \frac{I_{\text{verified}} \times \text{eCPM}}{\$1,000}$$
- Where $I_{\text{verified}}$ is the number of verified 3-second+ ad impressions served alongside the post.
- $\text{eCPM}$ is the effective cost per 1,000 impressions ($1.50 remnant to $30.00+ direct brand CPM).

#### 2. Post Payout Distribution Formulas:
- **Original Audio Post (100% Creator Owned):**
  $$E_{\text{creator}} = 0.55 \times R_{\text{post}}$$
- **Derivative Post (Reusing Third-Party Original Audio Track):**
  $$E_{\text{video\_creator}} = 0.35 \times R_{\text{post}}$$
  $$E_{\text{audio\_author}} = 0.20 \times R_{\text{post}}$$
  $$E_{\text{alldare\_platform}} = 0.45 \times R_{\text{post}}$$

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

Alldare operates on an active **Weekly Net-12 Payout Schedule (Disbursed Every Friday)**, using a **Rolling 5-Day Fraud Detection & Ad Clearing Buffer**:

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

Because external remnant ad networks (e.g. Carbon Ads) settle payouts on Net-30 terms while Alldare pays creators weekly (Net-12), Alldare fronts an 18-day gap ($\frac{18 \text{ days}}{7 \text{ days}} = 2.57 \text{ weekly cycles}$):

$$
\text{Required Cash Float} = \text{Active Creators } (N) \times \text{Avg Weekly Payout } (E) \times \mathbf{2.57}
$$

- **10 Creators:** ~$1,927 float required.
- **50 Creators:** ~$9,637 float required.
- *Note:* Alldare+ Subscription revenue and AdButler direct ads require **$0 float** (clears into bank account in 2 days).

---

### 6.3 Stripe Architecture & Tokenized Payment Security Specification

```mermaid
flowchart TD
    Customer["Customer / Subscriber"] --> PaymentAction{"Payment Action"}

    PaymentAction -->|"Subscribes to Alldare+ / Creator Pro"| StripeBilling["Stripe Billing & Subscriptions<br/>(Recurring Ingress Revenue)"]
    PaymentAction -->|"Buys Merch / Digital Downloads"| StripeConnect["Stripe Connect Express<br/>(Automated 95% Creator / 5% Platform Split)"]

    StripeBilling & StripeConnect --> TokenVault["Stripe PCI-DSS Level 1 Vault<br/>(Stores Card Data, CVV & Expiration)"]
    TokenVault --> TokenIssued["Returns Opaque Token: cus_xxx & pm_xxx"]
    TokenIssued --> AlldareDB["alldare-financial / alldare-commerce Database<br/>(Stores ONLY Opaque Tokens — ZERO Raw Credit Card PII)"]

    TokenIssued --> ExpressCheckout{"Subsequent Purchases"}
    ExpressCheckout -->|"Web / Mobile"| OneClick["1-Click Purchase (Uses Stored Token pm_xxx)"]
    ExpressCheckout -->|"iOS / Android Native"| Biometric["Apple Pay / Google Pay (Biometric FaceID Checkout)"]
```

#### 1. Dual Role of Stripe in Alldare:
- **Platform Subscriptions (Stripe Billing):** Processes recurring payments for `Alldare+` ($4.99/mo) and `Alldare Creator Pro` ($14.99/mo).
- **Creator E-Commerce & Payouts (Stripe Connect Express):** 
  - Onboards creators with automated KYC (W-9 / W-8BEN tax forms, bank routing).
  - Processes in-feed e-commerce orders, automatically transferring **95% directly to the Creator's account** while retaining the **5% Platform Fee**.

#### 2. Vaulting & PCI Compliance (Does Stripe Save Payment Info?):
- **Yes, Stripe Vaults Payment Data:** Stripe handles 100% of payment tokenization on its PCI-DSS Level 1 certified infrastructure.
- **Zero PCI Footprint for Alldare:** Alldare's servers (`alldare-financial`, `alldare-commerce`, PostgreSQL databases) store **0 bytes of credit card numbers, CVVs, or expiration dates**. 
- **Opaque Tokenization:** Stripe returns an opaque Customer Token (`cus_xxx`) and PaymentMethod Token (`pm_xxx`). Alldare stores only these token strings in PostgreSQL to reference the saved card.

#### 3. User Experience (Do Customers Have to Enter Payment Details Each Time?):
- **NO. 1-Click Frictionless Checkout:** Once a user subscribes or makes a single purchase, their payment method (`pm_xxx`) is securely linked to their profile token (`cus_xxx`).
- **Subsequent In-Feed Purchases:** Clicking "Buy Now" on a creator's $15 ebook or $25 t-shirt executes a **1-Click Purchase** instantly without re-entering card details.
- **Native Apple Pay & Google Pay:** Mobile app users (`alldare-mobile`) checkout in under 2 seconds via **FaceID / TouchID / Biometrics** using Stripe's native Payment Sheet.

---

### 6.4 Ad Sales Revenue Clearance, Net-30 Schedules & Stripe Integration

Advertising revenue in Alldare flows through **two distinct payment channels** with different clearance schedules:

```mermaid
flowchart TD
    AdTypes["Alldare Ad Revenue Sources"] --> ChannelA["Type A: Programmatic & Remnant Ad Networks<br/>(Carbon Ads / Playwire Network Fill)"]
    AdTypes --> ChannelB["Type B: Direct Brand Campaigns & Sponsorships<br/>(AdButler Sponsor Portal)"]

    ChannelA --> Net30["Net-30 Payment Terms<br/>(Paid 30 days after month end via ACH wire)"]
    Net30 --> FloatGap["Fronted by Alldare 18-Day Cash Float Reserve<br/>(Enables Weekly Net-12 Creator Friday Payouts)"]
    FloatGap --> StripeTransfer1["Stripe Connect Transfer API<br/>(Pushes 55% Ad Share to Creator Bank)"]

    ChannelB --> StripeInvoicing["Stripe Invoicing & Credit Card Ingress<br/>(Upfront Direct Brand Payment)"]
    StripeInvoicing --> Net2["Net-2 Instant Clearance<br/>(Funds available in 2 business days)"]
    Net2 --> StripeTransfer2["Stripe Connect Transfer API<br/>(Pushes 55% Ad Share to Creator Bank)"]
```

---

#### 1. Type A: Programmatic & Remnant Ad Networks (Carbon Ads / Playwire) — Net-30 Terms
- **Schedule:** Third-party programmatic ad networks operate on a **Net-30 payment schedule**. Impressions served during July are aggregated and paid out on **August 30th**.
- **How Stripe is Used:** The network pays Alldare via ACH wire transfer into Alldare's Stripe Treasury / bank account.
- **The Working Capital Float:** Because Alldare pays creators weekly on Net-12 terms (every Friday), Alldare uses its **$2,500–$10,000 Working Capital Float Reserve** to front the creator's 55% ad share before the network pays. When the Net-30 wire arrives on August 30th, it replenishes the reserve.

#### 2. Type B: Direct Brand Campaigns (AdButler) — Upfront Stripe Invoicing
- **Schedule:** Brands buying direct sponsorships ($15–$30+ CPMs) or custom campaign packages pay **upfront before the ad campaign runs (Net-0 to Net-2 clearance)**.
- **How Stripe is Used:** 
  - **Stripe Invoicing & Customer Portal:** Direct brands pay via credit card, ACH, or corporate invoice using Stripe.
  - **Fast Settlement:** Stripe clears funds into Alldare's account within **2 business days**.
  - **Zero Working Capital Float:** Direct brand ads require $0 float because cash settles into Stripe before creator weekly payouts occur.

#### 3. How Stripe Connect Disburses the Creator's 55% Ad Share:
Regardless of whether ad revenue originates from a Net-30 network or an upfront direct brand campaign:
- **`alldare-financial`** calculates the creator's 55% verified ad share every Monday.
- On Friday, `alldare-financial` invokes **Stripe Connect Transfer API** (`POST /v1/transfers`), pushing the creator's earnings directly into their linked bank account via Stripe Connect Express.

---

### 6.5 Automated ACH Reconciliation Pipeline (`alldare-financial`)

When an incoming ACH wire transfer (e.g. Net-30 remittance from Carbon Ads or direct brand ACH credit) arrives at Alldare's bank account, **`alldare-financial`** executes a 4-step automated reconciliation pipeline:

```mermaid
flowchart TD
    ExternalNetwork["External Ad Network (Carbon Ads)<br/>or Direct Brand Sponsor"] -->|Sends ACH Wire Transfer| StripeTreasury["Stripe Treasury / Bank Account"]

    StripeTreasury -->|Emits Webhook: treasury.financial_account.received_credits| FinancialService["alldare-financial Microservice<br/>(Spring Boot 4.x Webhook Listener)"]

    FinancialService --> MatchPending["1. Match ACH Statement Descriptor / Memo<br/>against Pending Invoice / Network Cycle ID"]

    MatchPending --> ValidateAmount{"Does ACH Amount Match Ledger Expectation?"}

    ValidateAmount -->|"Exact Match (100%)"| MarkSettled["2. Update Ledger: Status = SETTLED<br/>Replenish Working Capital Float Reserve"]
    ValidateAmount -->|"Variance Discrepancy"| EscrowReview["3. Flag Ledger: Status = VARIANCE_PENDING_REVIEW<br/>Alert Chatwoot Financial Support Queue"]

    MarkSettled --> LedgerRecord["4. Write Permanent Audit Entry to<br/>ad_network_reconciliations Table in Postgres"]
```

---

#### The 4-Step Automated Reconciliation Sequence:

1. **Webhook Ingress (`treasury.financial_account.received_credits`):**
   When an ACH deposit clears into Alldare's Stripe Treasury account, Stripe emits a real-time HTTP webhook event containing the transaction amount, currency (`USD`), deposit timestamp, and the ACH statement descriptor/memo string.
2. **Automated Memo & Cycle Matching:**
   `alldare-financial` parses the ACH memo string (e.g., `CARBONADS-JULY2026-PAYOUT` or Stripe Invoice ID `in_1M000000000`). It matches the incoming payment against the expected ledger entry in `monthly_revenue_cycles` or `direct_brand_invoices`.
3. **Ledger Status Update & Float Replenishment:**
   - **If Exact Match:** The ledger record status transitions from `PENDING_REMITTANCE` to `SETTLED`. The cleared funds automatically replenish the **Working Capital Float Reserve**, offsetting the weekly Net-12 creator payouts previously disbursed on Fridays.
   - **If Variance (Underpayment / Overpayment):** The status transitions to `VARIANCE_PENDING_REVIEW`, calculating the delta ($\Delta = \text{Expected} - \text{Received}$). An automated priority ticket is generated in the Chatwoot financial queue for human review.
4. **Immutable Audit Logging (`ad_network_reconciliations`):**
   An immutable ledger entry is recorded in PostgreSQL for corporate accounting, tax reporting (Form 1099-K/1099-MISC), and annual financial auditing.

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

E-Commerce functionality is decoupled into a dedicated microservice: **`alldare-commerce`**. It supports a **Dual E-Commerce Operating Model**: syncing with creators' external stores (Shopify, WooCommerce, Gumroad) OR providing a native out-of-the-box storefront powered by an off-the-shelf headless engine (**MedusaJS** or **Shopizer Java Spring Boot**).

> [!NOTE]
> Detailed e-commerce architecture, headless engine evaluations (MedusaJS vs Shopizer), event-driven order routing, database schemas, and PCI security specifications are fully documented in **[`docs/commerce_design.md`](file:///home/ben/Projects/alldare/docs/commerce_design.md)**.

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

### 9.2 Off-the-Shelf FLOSS & Java-Based Headless E-Commerce Evaluation Matrix

#### 1. Non-Java FLOSS Alternatives to MedusaJS:

| Solution | Tech Stack & Architecture | License | Strategic Evaluation for Alldare |
| :--- | :--- | :--- | :--- |
| **MedusaJS (Top Choice Node.js)** ⭐ | **Node.js / TypeScript + PostgreSQL + Redis.** 100% Headless REST API. | MIT License (100% FLOSS) | **Top Choice for Model B (Node.js).** Native multi-tenant creator support, digital file delivery, automated Stripe webhooks, and Redis event stream integration (`stream:commerce:orders`). |
| **Saleor E-Commerce** | **Python / Django + PostgreSQL + GraphQL API.** High-performance headless engine. | BSD-3 License (100% FLOSS) | **Top Alternative (Python).** Ultra-fast GraphQL API natively suited for Angular Web UI (`alldare-web`) and KMP Mobile (`alldare-mobile`). |
| **Sylius** | **PHP 8.2+ / Symfony + MySQL / PostgreSQL.** Headless & modular architecture. | MIT License (100% FLOSS) | Flexible PHP framework; good REST API, but requires separate PHP runtime environment. |
| **Bagisto** | **PHP 8.2+ / Laravel + MySQL.** Headless multi-vendor marketplace engine. | MIT License (100% FLOSS) | Strong multi-vendor support out of the box; Laravel-based REST API. |

---

#### 2. Java-Based Open-Source E-Commerce Alternatives (Spring Boot Ecosystem):

If Alldare chooses to align `alldare-commerce` 100% with the platform's core **Java 25 / Spring Boot 4.x microservice stack**, the following Java-native engines can be embedded or self-hosted:

| Java Solution | Tech Stack & Architecture | License | Strategic Evaluation for Alldare |
| :--- | :--- | :--- | :--- |
| **Shopizer (Top Java Choice)** ⭐ | **Java 17+ / Spring Boot + Spring Security + REST APIs + PostgreSQL.** Headless commerce engine. | MIT License (100% FLOSS) | **Top Java Choice.** Built natively on Spring Boot and REST APIs. Integrates 1-to-1 into Alldare's `alldare-parent` POM and Spring Cloud microservices mesh without running a separate Node.js container! |
| **Broadleaf Commerce (Community)** | **Java / Spring Boot + Hibernate + PostgreSQL.** Enterprise modular framework. | Apache 2.0 / Commercial | Powerful enterprise Java e-commerce framework; heavy footprint; advanced features require commercial enterprise license. |
| **Apache OFBiz** | **Java + Apache Derby / PostgreSQL.** Enterprise ERP and e-commerce suite. | Apache 2.0 (ASF FLOSS) | Extremely mature enterprise suite from the Apache Foundation; complex XML-based configuration; less aligned with modern Spring Boot 4.x REST microservices. |

---

#### 9.2.1 Deep-Dive: Shopizer Headless Configuration & Spring Boot Integration

**Yes! Shopizer is natively headless out of the box.** Its core engine (`sm-shop` / `shopizer-rest`) is decoupled into a set of pure, high-performance RESTful JSON APIs:

```mermaid
flowchart TD
    Clients["Alldare Clients"] --> WebUI["Angular 19+ Web UI (alldare-web)"]
    Clients --> MobileApp["Kotlin Multiplatform Mobile (alldare-mobile)"]

    WebUI & MobileApp -->|REST JSON API over HTTPS| ShopizerHeadless["alldare-commerce Microservice<br/>(Shopizer Engine / Spring Boot 4.x)"]

    subgraph "Shopizer Headless REST APIs (/api/v1/)"
        ShopizerHeadless --> CatalogAPI["/api/v1/products (Catalog & Search)"]
        ShopizerHeadless --> CartAPI["/api/v1/cart (Shopping Cart State)"]
        ShopizerHeadless --> CheckoutAPI["/api/v1/checkout (Stripe Payment Integration)"]
        ShopizerHeadless --> AdminAPI["/api/v1/private/merchant (Creator Dashboard)"]
    end

    ShopizerHeadless --> RedisEvent["Publish Event to stream:commerce:orders"]
    RedisEvent --> FinancialService["alldare-financial (Spring Boot 4.x)<br/>Calculates 95% Creator / 5% Platform Split"]
```

##### Key Advantages of Running Shopizer Headless in `alldare-commerce`:
1. **Zero HTML Rendering Overhead:** All legacy server-side HTML template rendering (JSP/Thymeleaf) is completely disabled. Shopizer acts exclusively as a headless REST API.
2. **Native Spring Boot 4.x Compatibility:** Inherits directly from `alldare-parent`, sharing Spring Security JWT validation, Spring Data JPA PostgreSQL drivers, and Spring Boot configuration properties.
3. **Unified Microservice Lifecycle:** Eliminates the need to maintain, build, and deploy a separate Node.js / Docker container for MedusaJS. The entire Alldare backend remains **100% Java Spring Boot**.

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
3. Schedules automatic payout disbursement on the next weekly Net-12 Friday payout cycle via Stripe Connect.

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
| **Third-Party Programmatic Ads** (AdButler / Carbon Ads) | **Visible in Feed** | **100% Filtered Out (Hidden)** | Subscribers pay $4.99/mo to skip network advertising. |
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

---

### 9.6 Datastore Schema Breakdown (MedusaJS vs. Shopizer PostgreSQL Databases)

Both MedusaJS and Shopizer run on **PostgreSQL** as their underlying relational database, but store information across different core domain tables:

```mermaid
flowchart TD
    subgraph "MedusaJS PostgreSQL Database (Node.js)"
        M1["Product Catalog & Variants<br/>(product, product_variant)"]
        M2["Collections & Tags<br/>(collection, product_tag)"]
        M3["Customer Store Profiles<br/>(customer, customer_group)"]
        M4["Carts & Line Items<br/>(cart, line_item)"]
        M5["Orders & Shipping Fulfillment<br/>(order, fulfillment, tracking_link)"]
        M6["Discounts & Gift Cards<br/>(discount, gift_card)"]
        M7["Payment Sessions & Transactions<br/>(payment, refund)"]
    end

    subgraph "Shopizer PostgreSQL Database (Spring Boot)"
        S1["Merchant Store Instances<br/>(MERCHANT_STORE)"]
        S2["Product Catalog & Descriptions<br/>(PRODUCT, PRODUCT_DESCRIPTION)"]
        S3["Product Options & Variants<br/>(PRODUCT_OPTION, PRODUCT_VARIANT)"]
        S4["Customer Profiles & Addresses<br/>(CUSTOMER, CUSTOMER_OPTION)"]
        S5["Shopping Carts & Items<br/>(SHOPPING_CART, SHOPPING_CART_ITEM)"]
        S6["Orders & Order Items<br/>(ORDERS, ORDER_ACCOUNT, ORDER_PRODUCT)"]
        S7["Shipping, Tax & Geozones<br/>(GEOZONE, TAX_RATE, COUNTRY)"]
    end
```

---

#### Detailed Data Storage Breakdown:

| Storage Data Category | MedusaJS PostgreSQL Schema | Shopizer PostgreSQL Schema | Information Preserved in Database |
| :--- | :--- | :--- | :--- |
| **Merchant / Store Profiles** | Embedded inside `store` & `user` tables. | `MERCHANT_STORE` table. | Store code, currency (USD), store name, merchant owner profile ID, store email. |
| **Product Catalog & Variants** | `product`, `product_variant`, `product_category`. | `PRODUCT`, `PRODUCT_DESCRIPTION`, `PRODUCT_VARIANT`. | SKUs, titles, localized descriptions, stock quantities, dimensions, price matrices, media URLs (`alldare-media` S3 links). |
| **Digital Goods & Downloads** | `attachment`, `product_variant` (digital flag). | `DIGITAL_PRODUCT`, `PRODUCT_DIGITAL`. | Encrypted asset keys for digital file downloads (ebooks, presets, audio stems) delivered via pre-signed S3 URLs. |
| **Shopping Carts & State** | `cart`, `line_item`, `shipping_method`. | `SHOPPING_CART`, `SHOPPING_CART_ITEM`. | Session IDs, active cart items, applied coupons, selected shipping methods. |
| **Orders & Fulfillment Data** | `order`, `line_item`, `fulfillment`, `tracking_link`. | `ORDERS`, `ORDER_PRODUCT`, `ORDER_STATUS_HISTORY`. | Order UUID, buyer profile ID, purchased items, total price, tax amount, shipping address, fulfillment status, and tracking numbers (Printful/Gelato API). |
| **Payment Transactions** | `payment`, `payment_session`, `refund`. | `ORDER_ACCOUNT`, `ORDER_TOTAL`. | Payment processor type (`stripe`), Stripe Charge / Transfer IDs, transaction status. *(Zero credit card numbers stored).* |

---

#### Alldare Data Isolation & Zero PII Leakage Principle:
1. **Raw Database UUID Linking:** Creator store instances are linked to `alldare-profiles` using raw database UUIDs.
2. **Zero Credit Card Storage:** Credit card numbers are handled **exclusively by Stripe / Stripe Connect**. Neither MedusaJS nor Shopizer stores raw PCI credit card numbers.
3. **Event Stream Decoupling:** `alldare-financial` receives only the `order_id`, `creator_account_id`, and `gross_amount` over Redis Stream `stream:commerce:orders` to calculate the 95% Creator / 5% Platform split.

---

## 11. Stripe Sandbox & Financial Service Implementation (`alldare-financial`)

### 11.1 Service Overview & Boundaries
The `alldare-financial` microservice is the centralized domain authority for billing, customer subscriptions, and financial ledgers. In Phase 0/1:
- **Scope Included:** User subscription billing (`CREATOR_GROWTH` $7.99/mo, `CREATOR_PRO` $14.99/mo, `ALLDARE_PLUS` $4.99/mo, `FREE`), Stripe Checkout sessions, Stripe Customer Portal, webhook ingestion, and profile tier synchronization.
- **Scope Excluded (Phase 2):** Stripe Connect Express creator payouts, weekly Net-12 disbursements, 60-day Retroactive Viral Escrow, and bank transfers are deferred.
- **Port Topology:** HTTP `8087`, gRPC `9087`.

```mermaid
flowchart TD
    Client["Client / Browser<br/>(alldare-publisher)"] -->|"HTTPS /api/v1/billing/*"| Gateway["OpenResty Edge Gateway<br/>(alldare-gateway:443)"]
    StripeWebhook["Stripe Cloud Webhook"] -->|"POST /api/v1/billing/webhook<br/>(Unauth Bypass)"| Gateway

    Gateway -->|"Proxy Webhook"| FinancialHTTP["alldare-financial (HTTP:8087)"]
    Gateway -->|"JWT Verified"| ApiBFF["alldare-api (BFF)"]
    ApiBFF -->|"gRPC FinancialService"| FinancialgRPC["alldare-financial (gRPC:9087)"]

    FinancialgRPC --> DB[("PostgreSQL 16<br/>alldare_financial")]
    FinancialHTTP --> DB
    FinancialHTTP -->|"Sync Profile Tier (gRPC)"| Profiles["alldare-profiles (gRPC:9083)"]
    FinancialHTTP -->|"Publish Event"| Redis[("Redis Stream<br/>stream:financial")]
```

### 11.2 Dual-Mode Operation (Mock Sandbox vs. Live Stripe Test Mode)
To ensure reliable local development and continuous automated integration without requiring live network access to external Stripe APIs, `alldare-financial` includes dual operating modes:

1. **Local Mock Sandbox Mode (`STRIPE_MOCK_SANDBOX=true`):**
   - Enabled by default for local development, docker compose, and CI unit/smoke tests.
   - Generates deterministic mock checkout sessions (`cs_test_mock_<uuid>`) and portal sessions (`?portal_session=mock`).
   - Automatically provisions customer records if a user on the Free tier requests the customer portal.
   - Zero outbound HTTP calls to Stripe servers.
2. **Live Stripe Test Mode (`STRIPE_MOCK_SANDBOX=false`):**
   - Active when configured with real Stripe sandbox keys:
     - `STRIPE_API_KEY=sk_test_...`
     - `STRIPE_WEBHOOK_SECRET=whsec_...`
     - `STRIPE_PRICE_CREATOR_GROWTH=price_...` ($7.99/mo)
     - `STRIPE_PRICE_CREATOR_PRO=price_...` ($14.99/mo)
     - `STRIPE_PRICE_ALLDARE_PLUS=price_...` ($4.99/mo)
   - Performs HMAC-SHA256 signature verification via `stripeApiAdapter.constructEvent()`.

### 11.3 Webhook Event Lifecycle
Stripe webhooks enter through `/api/v1/billing/webhook` (bypassing JWT verification at the edge gateway) and are processed with safe deserialization fallback (`deserializeUnsafe()`):
- **`checkout.session.completed`**: Upserts `financial_customers` and `financial_subscriptions`, invokes `ProfileService.updateSubscriptionTier` over gRPC to allocate storage quota (e.g. 25 GB for `CREATOR_GROWTH`, 100 GB for `CREATOR_PRO`), and publishes a `SubscriptionChangedEvent` to `stream:financial`.
- **`customer.subscription.updated`**: Synchronizes current billing status (`ACTIVE`, `PAST_DUE`, `CANCELED`) and subscription period dates.
- **`customer.subscription.deleted`**: Reverts subscription status to `FREE` and triggers profile quota recalibration.
- **`invoice.payment_succeeded` / `invoice.payment_failed`**: Updates real-time payment settlement state.


