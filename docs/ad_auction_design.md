# Real‑Time Ad Auction System — Design Document

> [!NOTE]
> This is an **architectural design document**, not an implementation plan. It captures the auction mechanics, data flows, ML integration, privacy constraints, and service topology for Alldare's eventual internal ad auction engine. This is a **future-phase** design — v1 uses Kevel as the ad infrastructure layer (see monetization_design.md).

---

## 1. Goals & Non‑Goals

### Goals
- Design a **first-party, privacy-preserving real-time auction** that never shares user data externally
- Support **contextual and on-platform behavioural** targeting using only signals generated within Alldare
- Complete each auction in **<100ms end-to-end** (slot detection to creative rendered)
- Implement **second-price auction mechanics** with a configurable floor price
- Handle **budget pacing**, **frequency capping**, and **fraud detection** in-platform
- Integrate with **DragonflyDB** for all hot-path auction state
- Publish auction events to `alldare-statistics` for reporting and ML model training

### Non‑Goals
- External DSP/SSP integration (out of scope — Kevel handles this in early phases)
- Video transcoding (handled by `alldare-media`)
- Advertiser billing (handled by `alldare-billing`)
- Audience data purchased from third parties (prohibited by Alldare's privacy policy)
- Cross-device tracking or fingerprinting

---

## 2. New Service: `alldare-ads`

The auction engine lives in a new dedicated microservice following the existing Spring Boot 4.x / Java 25 pattern.

### Responsibilities

| Responsibility | Description |
|----------------|-------------|
| **Campaign management** | CRUD for advertiser campaigns, ad sets, and creatives |
| **Targeting rules** | Store and evaluate contextual + on-platform signal targeting criteria |
| **Auction engine** | Receive slot requests, score eligible campaigns, determine winner, apply clearing price |
| **Budget pacing** | Track spend in real time; throttle campaigns approaching their daily budget |
| **Frequency capping** | Track per-user, per-campaign impression counts; exclude over-exposed campaigns |
| **Creative delivery** | Return the winning creative reference; rendering happens client-side |
| **Impression & click tracking** | Record auction outcomes for billing and ML training |
| **Fraud detection** | Identify bot clicks, click farms, and invalid traffic |
| **Reporting API** | Expose campaign performance data to the advertiser dashboard |

---

## 3. Auction Architecture

### Request flow

```mermaid
sequenceDiagram
    participant Client as Client (App / Web)
    participant Feed as alldare-feeds
    participant Ads as alldare-ads
    participant DFD as DragonflyDB
    participant DB as PostgreSQL

    Client->>Feed: GET /v1/feed
    Feed->>Feed: Assemble organic post list
    Feed->>Ads: POST /v1/auction/request<br/>{ slotId, context, userId_hash, signals }
    Note over Ads: Auction runs entirely here
    Ads->>DFD: Check subscription status
    DFD-->>Ads: tier = "free" → proceed
    Ads->>DFD: Load eligible campaigns (cached)
    Ads->>DFD: Check frequency caps per campaign
    Ads->>DFD: Check pacing state per campaign
    Ads->>Ads: Score remaining candidates:<br/>bid × P(engagement) × quality
    Ads->>Ads: Sort by score, apply floor price
    Ads->>Ads: Determine winner, calculate clearing price
    Ads->>DFD: Increment impression counter
    Ads->>DB: Write impression record (async via outbox)
    Ads-->>Feed: AuctionResult { creativeId, renderUrl, clickUrl }
    Feed-->>Client: Feed response with ad slot filled
```

### Slot request payload

```json
{
  "slot_id": "feed-position-3",
  "user_id_hash": "sha256-rotating-hash",
  "context": {
    "hashtags": ["basketball", "nba", "sneakers"],
    "content_category": "sports",
    "post_format": "video"
  },
  "signals": {
    "region": "US/CA",
    "device_type": "mobile",
    "os": "iOS",
    "language": "en-US",
    "local_hour": 20,
    "session_depth": 12
  },
  "constraints": {
    "ad_formats": ["image_1x1", "video_9x16"],
    "floor_price_cpm": 1.50,
    "timeout_ms": 80
  }
}
```

> [!IMPORTANT]
> **The `user_id_hash` is a rotating opaque hash, not a persistent user ID.** It rotates daily and cannot be reverse-mapped to a real user ID by any external party. It exists solely to enable frequency capping within a session window.

### Auction result payload

```json
{
  "auction_id": "uuid",
  "winner": {
    "campaign_id": "uuid",
    "creative_id": "uuid",
    "creative_url": "https://cdn.alldare.online/ads/creative-xyz.jpg",
    "click_url": "https://api.alldare.online/v1/ads/click/{auctionId}",
    "impression_url": "https://api.alldare.online/v1/ads/impression/{auctionId}",
    "clearing_price_cpm": 4.21,
    "ad_format": "image_1x1",
    "label": "Sponsored"
  },
  "no_fill": false
}
```

No fill → feed slot is left empty or collapsed. Never show an error state to the user.

---

## 4. Scoring Algorithm

### The formula

```
Score = Bid_CPM  ×  P(engagement)  ×  Quality_Score  ×  Relevance_Score
```

| Factor | Range | What it represents |
|--------|-------|-------------------|
| `Bid_CPM` | Floor–∞ | Advertiser's max CPM bid |
| `P(engagement)` | 0.0–1.0 | ML model's predicted click/view probability for this user × ad combination |
| `Quality_Score` | 0.5–1.5 | Creative quality, policy compliance, landing page score. Multiplier — poor quality reduces effective bid. |
| `Relevance_Score` | 0.5–1.5 | How well the ad's targeting keywords match the slot context. Contextual match multiplier. |

### Scoring example

```
Nike campaign:
  Bid:       $6.00 CPM
  P(click):  0.018  (1.8% predicted CTR)
  Quality:   0.95   (good creative, valid landing page)
  Relevance: 1.30   (hashtags #basketball, #sneakers match perfectly)
  Score = 6.00 × 0.018 × 0.95 × 1.30 = 0.1334

Spotify campaign:
  Bid:       $4.50 CPM
  P(click):  0.031  (3.1% predicted CTR — better engagement signal)
  Quality:   1.10   (excellent creative, high historical engagement)
  Relevance: 0.90   (music ad in sports context — partial match)
  Score = 4.50 × 0.031 × 1.10 × 0.90 = 0.1385  ← WINS

Spotify wins despite a lower bid because its predicted engagement is higher.
This incentivises advertisers to create relevant, high-quality ads.
```

### Why this matters for revenue

An engagement-weighted auction maximises **expected platform revenue** (Bid × P(engagement)) rather than just raw bid. It also creates a virtuous cycle — advertisers who make relevant ads win more and pay less per impression, so they keep spending. Advertisers who make irrelevant ads pay more and get worse results, so they improve or leave.

---

## 5. Auction Type: Second-Price with Floor

### Mechanics

```
Ranked bids (after scoring):
  Spotify:  score 0.1385  (effective bid: $4.50)
  Nike:     score 0.1334  (effective bid: $6.00)
  Apple:    score 0.0980  (effective bid: $8.00)
  Floor:    $1.50 CPM

Winner: Spotify
Clearing price: max(floor, second_highest_effective_bid + $0.01)
             = max($1.50, $4.50 + $0.01)
             = $4.51 CPM

Spotify is billed $4.51 CPM, not $4.50.
Nike's $6.00 bid never transacts.
```

### Why second-price?

- **Truthful bidding incentive**: Every advertiser's dominant strategy is to bid their true maximum value. No benefit to underbidding.
- **Advertiser trust**: Advertisers know they'll never pay more than one cent above the next-best offer.
- **Efficient allocation**: The slot always goes to the advertiser who values it most (after quality adjustment).

### Floor price

The floor price serves two purposes:
1. **Revenue floor**: Ensures no impression is given away below minimum acceptable value.
2. **Quality gate**: Very low bids typically come from low-quality advertisers. A floor price filters them out.

Floor prices are configurable:
- Global default (e.g., $1.50 CPM)
- Per-placement overrides (premium slots = higher floor)
- Per-category overrides (finance content = higher floor, $5.00)

---

## 6. Targeting Model

### Signal taxonomy

All signals are **on-platform only**. No external data is ever purchased or ingested.

```
Contextual signals (no user identity required):
  • hashtags in surrounding posts
  • content category (sports, music, food, tech…)
  • post format (text, image, video, carousel)
  • time of day / day of week
  • geographic region (country / state, coarse)
  • language / locale
  • device type (mobile / desktop / tablet)
  • OS (iOS / Android / web)

On-platform behavioural signals (derived from user's own activity):
  • hashtags the user frequently engages with
  • content categories with high watch-time
  • creator types they follow
  • posting frequency (active creator vs. consumer)
  • session depth (engaged vs. quick browse)

Subscription signal:
  • Alldare+ or Pro → no ad slot served (checked first, auction skipped)
```

### Targeting criteria on campaigns

Advertisers set targeting criteria when creating an ad set:

```json
{
  "targeting": {
    "regions": ["US", "CA", "GB"],
    "languages": ["en"],
    "device_types": ["mobile"],
    "content_categories": ["sports", "fitness"],
    "keywords": ["basketball", "nba", "gym"],
    "keyword_match": "any",
    "exclude_keywords": ["gambling", "alcohol"]
  }
}
```

The auction engine filters campaigns to only those whose targeting criteria match the slot's context signals before scoring.

---

## 7. Frequency Capping

Prevents a user from seeing the same ad too many times, which degrades experience and wastes advertiser budget.

### DragonflyDB implementation

```
# Per-user, per-campaign impression count (24h window)
INCR  freq:{user_hash}:{campaignId}:daily
EXPIRE freq:{user_hash}:{campaignId}:daily  86400

# Per-user, per-campaign impression count (lifetime of campaign)
INCR  freq:{user_hash}:{campaignId}:total

# Check before including campaign in auction:
count = GET freq:{user_hash}:{campaignId}:daily
IF count >= campaign.daily_frequency_cap → exclude from auction
```

### Default caps

| Cap type | Default limit | Configurable? |
|----------|-------------|---------------|
| Per-campaign, per-day | 3 impressions | ✅ Advertiser sets |
| Per-campaign, per-hour | 1 impression | ✅ Advertiser sets |
| Total ads per user per feed session | 20% of posts | Platform-level only |

---

## 8. Budget Pacing

Prevents campaigns from exhausting their daily budget in the first hour of the day.

### Algorithm: Token Bucket with Probabilistic Throttling

```
Every campaign has a "token bucket":
  - Capacity: daily_budget
  - Refill rate: daily_budget / 86400 tokens per second (even pacing)
  - Each auction win deducts clearing_price from the bucket

Before including a campaign in an auction:
  remaining_budget = GET budget:{campaignId}:remaining
  expected_spend_rate = remaining_budget / seconds_left_in_day
  current_spend_rate = GET spend_rate:{campaignId}:rolling_5min

  IF current_spend_rate > expected_spend_rate * 1.2:
    throttle_probability = 1 - (expected_spend_rate / current_spend_rate)
    IF random() < throttle_probability → skip this auction
  ELSE:
    → include in auction
```

### DragonflyDB budget keys

```
# Current remaining budget (decremented on each win)
DECRBYFLOAT  budget:{campaignId}:remaining  {clearing_price}

# Daily budget reset (midnight UTC)
SET  budget:{campaignId}:remaining  {daily_budget}  EXAT  {next_midnight_unix}

# Rolling 5-minute spend rate (for pacing calculation)
ZADD  spend:{campaignId}:events  {timestamp}  {price}
ZREMRANGEBYSCORE  spend:{campaignId}:events  0  {5_minutes_ago}
spend_rate = ZRANGEBYSCORE sum over last 5 minutes
```

---

## 9. Fraud Detection

Invalid traffic (bots, click farms) wastes advertiser budget and destroys trust. Detection must happen in real time.

### Click validation signals

| Signal | Normal pattern | Suspicious pattern |
|--------|---------------|-------------------|
| **Click-to-impression ratio** | 0.5–5% CTR | >20% CTR on a campaign → likely bot |
| **Click timing** | Human: 0.3–30 seconds after impression | <0.1s → programmatic click |
| **IP velocity** | 1–3 ad interactions per IP per hour | >50/hour → click farm |
| **User-agent consistency** | Matches device type | Mismatch → spoofing |
| **Session depth at click** | Clicks occur after organic engagement | Click on first ad, first second → suspicious |
| **Geographic consistency** | Device locale matches region signal | Mismatch → potential VPN/proxy |

### Real-time fraud filter (DragonflyDB)

```
# Per-IP click velocity (1-hour window)
INCR  fraud:ip:{ip_hash}:clicks:1h
EXPIRE fraud:ip:{ip_hash}:clicks:1h  3600
IF count > 50 → block click, flag for review

# Known bad IP blocklist (updated from fraud analysis pipeline)
SISMEMBER  fraud:ip_blocklist  {ip_hash}
IF member → reject impression entirely

# User-agent consistency check
HGET  session:{user_hash}  user_agent
IF stored_ua != current_ua → flag for review
```

### Post-auction fraud analysis

All impression and click events are streamed to `alldare-statistics` for batch fraud analysis:
- ML model trained on historical valid/invalid traffic patterns
- Flagged impressions are credited back to the advertiser automatically
- Accounts with sustained invalid traffic are suspended

---

## 10. Data Model (`alldare-ads` PostgreSQL)

```sql
-- Advertiser accounts
CREATE TABLE advertisers (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name            VARCHAR(100) NOT NULL,
    contact_email   VARCHAR(255) NOT NULL,
    billing_id      UUID,                       -- ref to alldare-billing
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Campaigns
CREATE TABLE campaigns (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    advertiser_id   UUID NOT NULL REFERENCES advertisers(id),
    name            VARCHAR(100) NOT NULL,
    objective       VARCHAR(20) NOT NULL
                    CHECK (objective IN ('awareness','clicks','installs','conversions')),
    status          VARCHAR(10) NOT NULL DEFAULT 'draft'
                    CHECK (status IN ('draft','active','paused','ended','rejected')),
    daily_budget    NUMERIC(10,4) NOT NULL,
    total_budget    NUMERIC(10,4),
    start_date      DATE NOT NULL,
    end_date        DATE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Ad sets (targeting + bid for a campaign)
CREATE TABLE ad_sets (
    id                      UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    campaign_id             UUID NOT NULL REFERENCES campaigns(id),
    name                    VARCHAR(100) NOT NULL,
    bid_cpm                 NUMERIC(8,4) NOT NULL,
    daily_frequency_cap     INT NOT NULL DEFAULT 3,
    hourly_frequency_cap    INT NOT NULL DEFAULT 1,
    targeting               JSONB NOT NULL,         -- targeting criteria object
    status                  VARCHAR(10) NOT NULL DEFAULT 'active',
    created_at              TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Creatives (the actual ad content)
CREATE TABLE creatives (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    ad_set_id       UUID NOT NULL REFERENCES ad_sets(id),
    format          VARCHAR(20) NOT NULL
                    CHECK (format IN ('image_1x1','image_16x9','video_9x16','video_1x1','carousel')),
    media_id        UUID NOT NULL,              -- ref to alldare-media file_metadata.id
    headline        VARCHAR(50),
    body            VARCHAR(150),
    cta             VARCHAR(20),               -- "Shop Now", "Learn More", etc.
    destination_url TEXT NOT NULL,
    quality_score   NUMERIC(3,2) DEFAULT 1.00, -- updated periodically by ML pipeline
    status          VARCHAR(10) NOT NULL DEFAULT 'pending_review',
    reviewed_at     TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Auction outcomes (append-only impression log)
CREATE TABLE impressions (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    auction_id      UUID NOT NULL,
    campaign_id     UUID NOT NULL,
    ad_set_id       UUID NOT NULL,
    creative_id     UUID NOT NULL,
    user_hash       VARCHAR(64) NOT NULL,       -- rotating hash, not real user ID
    slot_id         VARCHAR(50) NOT NULL,
    clearing_price  NUMERIC(8,4) NOT NULL,
    context_signals JSONB,                      -- hashtags, category, etc. at auction time
    served_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    viewable        BOOLEAN,                    -- updated when viewability confirmed
    clicked         BOOLEAN NOT NULL DEFAULT FALSE,
    click_at        TIMESTAMPTZ,
    fraud_flag      BOOLEAN NOT NULL DEFAULT FALSE
);

CREATE INDEX idx_impressions_campaign ON impressions (campaign_id, served_at DESC);
CREATE INDEX idx_impressions_creative ON impressions (creative_id, served_at DESC);
```

---

## 11. DragonflyDB Hot-Path State

Everything the auction engine touches on the critical path lives in DragonflyDB — no PostgreSQL reads during auction execution.

```
# Active campaign index (refreshed every 60s from DB)
SMEMBERS  active_campaigns  →  set of campaign UUIDs currently eligible

# Campaign targeting cache (refreshed when campaign is updated)
HGETALL  campaign:{campaignId}:targeting
  regions          ["US","CA"]
  categories       ["sports","fitness"]
  keywords         ["basketball","nba"]
  bid_cpm          6.00
  floor_price      1.50
  quality_score    0.95
  daily_freq_cap   3
  hourly_freq_cap  1

# Remaining budget
GET  budget:{campaignId}:remaining  →  float

# Pacing state
HGETALL  pacing:{campaignId}
  throttle_probability  0.23
  last_updated          <timestamp>

# Frequency cap counters
GET  freq:{userHash}:{campaignId}:daily
GET  freq:{userHash}:{campaignId}:hourly

# Fraud signals
SISMEMBER  fraud:ip_blocklist  {ipHash}
GET  fraud:ip:{ipHash}:clicks:1h
```

---

## 12. Privacy Constraints (Hardcoded)

These are non-negotiable architectural constraints, not configurable settings:

| Constraint | Implementation |
|------------|---------------|
| **No persistent user ID in auction** | `user_id_hash` rotates every 24 hours. No join back to real user ID is possible from outside the platform. |
| **No external bid requests** | The auction is entirely internal. No bid request leaves `alldare-ads`. |
| **No PII in impression log** | `impressions` table stores only `user_hash`, never email/phone/name. |
| **No cross-service user data merge** | `alldare-ads` cannot query `alldare-profiles` for individual user attributes. It receives only the signals included in the slot request. |
| **Contextual signals only from feeds** | `alldare-feeds` assembles the context signals (hashtags, category) from organic content — not from user profile data. |
| **E2EE messages are never a signal** | Technically impossible — but architecturally enforced: `alldare-ads` has no connection to `alldare-messaging`. |
| **Subscriber skip** | Alldare+ and Pro users: auction is never invoked. The check happens in `alldare-feeds` before calling `alldare-ads`. |

---

## 13. Event Stream Integration

`alldare-ads` publishes to DragonflyDB streams for downstream consumers.

```
XADD stream:ad_impressions *
    auction_id      <uuid>
    campaign_id     <uuid>
    creative_id     <uuid>
    user_hash       <hash>
    clearing_price  4.51
    context         { hashtags: [...], category: "sports" }
    served_at       <iso8601>

XADD stream:ad_clicks *
    auction_id      <uuid>
    campaign_id     <uuid>
    user_hash       <hash>
    time_to_click   2.4          # seconds after impression
    fraud_signals   { ip_velocity: 2, timing_ok: true }
    clicked_at      <iso8601>
```

| Consumer | What it does with the event |
|----------|-----------------------------|
| `alldare-statistics` | Aggregate impressions/clicks/CTR for advertiser reporting; feed ML training pipeline |
| `alldare-billing` | Accumulate spend per campaign for invoicing |
| Fraud pipeline (future) | Real-time invalid traffic detection and credit-back |

---

## 14. Creative Review Pipeline

All creatives go through a review process before serving:

```
Advertiser submits creative
        │
        ▼
Automated review (ML classifier):
  • Content policy check (no prohibited categories)
  • Image/video analysis (adult content, violence, etc.)
  • Landing page reachability check
  • Brand safety score
        │
        ├──► PASS → status = "active", quality_score set
        │
        └──► FAIL or UNCERTAIN → status = "pending_human_review"
                                          │
                                          ▼
                                Human reviewer (Alldare moderation team)
                                → Approve or reject with reason
```

---

## 15. Phased Build Plan

| Phase | What's built | Capability |
|-------|-------------|------------|
| **v1 — Kevel integration** | Ad slot in feed rendered via Kevel API | External auction, contextual only |
| **v2 — Internal campaign management** | `alldare-ads` service with campaign CRUD, creative upload, basic contextual targeting | Own advertiser relationships, Kevel as the auction engine |
| **v3 — Internal auction engine** | Full scoring algorithm, second-price auction, frequency capping, budget pacing | Kevel replaced for first-party campaigns; Kevel/EthicalAds as remnant fill |
| **v4 — ML-powered scoring** | P(engagement) model trained on Alldare impression data | Engagement-weighted auction, CPM improves significantly |
| **v5 — Conversion tracking** | Advertiser SDK/pixel for on-platform conversions (app installs, sign-ups) | CPA/CPI bidding enabled |

---

## 16. Open Questions & Future Decisions

| # | Question | Options | Notes |
|---|----------|---------|-------|
| 1 | **Auction timeout — 80ms or stricter?** | 50ms / 80ms / 100ms | 80ms is industry standard. Mobile networks may need more headroom. |
| 2 | **Floor price strategy** | Fixed global floor vs. dynamic floor based on historical clearing prices | Dynamic floor maximises revenue but is more complex. v1 = fixed. |
| 3 | **P(engagement) model cold start** | Use quality × relevance proxy until enough impression data exists | Need ~1M impressions per creative to train a meaningful CTR model. |
| 4 | **Multi-slot auctions** | Run a single auction request for all slots in a feed load vs. one per slot | Batch request reduces latency. Requires portfolio optimisation (no two ads from same advertiser in same feed load). |
| 5 | **Viewability measurement** | Client-side Intersection Observer reports when ad enters/exits viewport | Required for accurate CPM billing — impression only counts if ad was actually seen. |
| 6 | **Ad slot positions** | Fixed positions (post 3, post 6…) vs. ML-optimised positions | ML-optimised positions improve revenue but require experimentation infrastructure. v1 = fixed. |
| 7 | **Creative A/B testing** | Allow advertisers to upload multiple creatives per ad set; system rotates and learns | Standard feature — build into ad set model from the start (already supports multiple creatives per ad set). |
| 8 | **Guaranteed / reserved buys** | Brands pay a fixed CPM for a guaranteed number of impressions (no auction) | Direct-sold deals are the highest-CPM inventory. Requires a separate reservation system alongside the auction. |
| 9 | **Brand safety controls** | Allow advertisers to block their ads appearing next to specific content categories | Standard requirement for brand advertisers (e.g., financial brand doesn't want ad next to cryptocurrency content). |
| 10 | **Self-serve advertiser dashboard** | Web UI for campaign creation, targeting, creative upload, reporting | Required for scale. Could be part of `alldare-frontend` or a separate app. |

---

## 17. Executive Recommendations & Strategic Decision Summary

### 17.1 Recommended Build & Migration Roadmap

```mermaid
flowchart LR
    P1["Phase 1: External API<br/>(AdButler / Kevel + EthicalAds)"] --> P2["Phase 2: Build alldare-ads<br/>(Direct Campaign CRUD)"]
    P2 --> P3["Phase 3: Native Auction Engine<br/>(Second-Price in DragonflyDB)"]
    P3 --> P4["Phase 4: ML Scoring<br/>(P(engagement) Model)"]
    P4 --> P5["Phase 5: Performance Marketing<br/>(CPA / CPI App Installs)"]
```

| Phase | Recommended Action | Financial & Operational Impact |
| :--- | :--- | :--- |
| **Phase 1 (Launch)** | Integrate AdButler ($149/mo) or Kevel ($250/mo) with EthicalAds ($0/mo) fallback via lightweight JSON API. | Rapid time-to-market. Zero custom ad engine code required for launch. |
| **Phase 2 (Campaign Ingestion)** | Build `alldare-ads` microservice (Spring Boot 4.x / JDK 25) for direct brand campaign management. | Ingest direct-sold brand campaigns paying $10.00 – $30.00+ CPM. |
| **Phase 3 (Native Engine)** | Activate native second-price auction engine running in DragonflyDB (~2ms latency). | **Replaces external SaaS ad servers**, permanently eliminating monthly SaaS ad-server fees. |
| **Phase 4 (ML Optimization)** | Train $P(\text{engagement})$ CTR prediction models on `alldare-statistics` impression data. | Maximizes platform CPM yields by weighting bids by predicted engagement. |

---

### 17.2 Recommended Auction Engine Parameters

1. **Second-Price Clearing Mechanics:** Winner pays the second-highest bid price + **$0.01**. Encourages true-value bidding.
2. **Strict Latency Budget:** **80ms maximum execution timeout** (50ms internal processing + 30ms mobile network buffer).
3. **DragonflyDB In-Memory Hot-Path:** Store active campaign targets, daily budget pacing counters, and user frequency caps in DragonflyDB hashes for sub-3ms evaluation.
4. **Ad Viewability Standard:** Enforce **50% Viewport Visibility** via client-side `IntersectionObserver` before recording a billable ad impression.
5. **Batch Feed Requests:** Fetch all feed ad slots in a single batch request during feed initialization to eliminate per-slot network roundtrips.
6. **Privacy Isolation Guardrail:** Enforce zero external bid requests, zero PII logging, and total E2EE chat boundary isolation.

---

### 17.3 Kevel Alternatives & SaaS Infrastructure Recommendation Matrix

| Provider / Option | Infrastructure Type | Monthly Cost | Recommendation & Evaluation Rationale |
| :--- | :--- | :--- | :--- |
| **AdButler (Recommended Launch SaaS)** | Commercial REST API SaaS | **$149 / month** (Up to 1M impressions) | **Recommended Launch SaaS Provider.** 40–70% cheaper than Kevel ($250–$500/mo). Fast JSON decision API with native feed ad support. |
| **Custom In-House Engine (`alldare-ads`)** | Native Microservice | **$0 SaaS Fees** | **Recommended Long-Term Target (Phase 3).** Replaces all third-party ad server SaaS fees with a native second-price auction in DragonflyDB. |
| **EthicalAds (Recommended Remnant Network)** | Contextual Ad Network | **$0 / month** (Pays Alldare 70% rev-share) | **Recommended Remnant Network.** Fills unsold ad slots with privacy-clean contextual ads ($1.50–$3.00 CPM). |
| **Kevel (Adzerk)** | Commercial REST API SaaS | $250 – $500+ / month | Viable SaaS alternative to AdButler, but has a higher starter tier price. |
| **Revive Adserver** | Open-Source Self-Hosted | $0 / month (PHP/MySQL) | Requires separate PHP server maintenance; less ideal for Java microservices mesh. |
| **Google Ad Manager (GAM)** | Big Tech Enterprise | Free up to 90M impressions | **Not Recommended.** Conflicts with Alldare's privacy brand due to heavy third-party user tracking. |

