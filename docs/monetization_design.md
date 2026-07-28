# Monetization & Ad‑Free Subscription — Design Document

> [!NOTE]
> This is an **architectural and business design document**, not an implementation plan. It captures the economics, pricing rationale, revenue projections, and open questions so the strategy is ready when implementation begins.

---

## 1. Goals & Non‑Goals

### Goals
- Define a **dual monetization model**: ad revenue from free users + subscription revenue from paying users
- Establish **pricing** for an ad‑free subscription tier that exceeds per‑user ad revenue
- Model **revenue projections** at various scale milestones
- Identify **strategies to maximize subscription conversion** without degrading the free experience
- Align monetization with Alldare's **privacy‑first, E2EE brand identity**

### Non‑Goals (for v1)
- Full ad platform architecture (auction engine, targeting ML, advertiser dashboard) — separate design doc
- Creator monetization / tipping / revenue share — separate design doc
- Enterprise / B2B offerings

---

## 2. How Social Media Ad Revenue Works

### The auction loop

Every time a user scrolls to an ad‑eligible slot in their feed, a real‑time auction runs:

```mermaid
flowchart TB
    A["User scrolls feed"] --> B["Ad server identifies<br/>ad‑eligible slot"]
    B --> C["Query: which campaigns<br/>target this user?"]
    C --> D["Multiple campaigns match"]
    D --> E["Score each ad:<br/>bid × P(engagement) × quality"]
    E --> F["Rank by score"]
    F --> G["Winner pays<br/>(2nd‑price auction)"]
    G --> H["Ad rendered in feed"]
    H --> I["Track: impression,<br/>viewability, clicks, conversions"]
```

### Scoring formula

```
Ad Score = Bid × P(engagement) × Ad Quality Score
```

- **Bid**: how much the advertiser will pay
- **P(engagement)**: ML prediction of how likely this user clicks/converts
- **Ad Quality Score**: creative quality, relevance, policy compliance

A lower bid can win if the ad is more relevant — the platform optimizes for total revenue (bid × engagement rate).

### Pricing models

| Model | Advertiser pays when… | Typical use |
|-------|----------------------|-------------|
| **CPM** (cost per mille) | Ad shown 1,000 times | Brand awareness |
| **CPC** (cost per click) | User clicks the ad | Website traffic |
| **CPA / CPI** (cost per action/install) | User completes a specific action | Performance marketing |
| **CPV** (cost per view) | User watches video for X seconds | Video campaigns |

### CPM rates by vertical

| Advertiser vertical | Typical CPM | Why |
|--------------------|------------|-----|
| Finance / insurance | $30–60 | Customer lifetime value is massive |
| Legal services | $25–50 | Single client worth $5K–$50K |
| B2B / SaaS | $20–40 | Enterprise contracts worth $50K+ |
| E‑commerce / retail | $8–15 | Direct, measurable ROI |
| Gaming (app installs) | $10–25 | Whales spend thousands in‑app |
| CPG / food & beverage | $5–12 | Mass market, lower per‑unit margin |
| Entertainment | $3–8 | Awareness‑driven, harder to measure |

---

## 3. Per‑User Value Analysis

### Platform ARPU benchmarks (Annual Revenue Per User)

| Platform | Global ARPU | US/Canada ARPU |
|----------|------------|----------------|
| Meta (Facebook) | ~$42/yr | ~$235/yr |
| Instagram | ~$30/yr | ~$160/yr |
| TikTok | ~$11/yr | ~$60/yr |
| X (Twitter) | ~$6/yr | ~$30/yr |
| Snapchat | ~$5/yr | ~$20/yr |

### Why engagement multiplies value

| Factor | Average user | Highly engaged user | Multiplier |
|--------|-------------|-------------------|------------|
| Time on platform | 30 min/day | 2+ hours/day | 4× more ad slots |
| Sessions per day | 3–5 | 10–20 | More auction opportunities |
| Click‑through rate | 0.5–1% | 2–5% | Higher predicted engagement = platform charges more |
| Conversion rate | 1–2% of clicks | 3–5% of clicks | Advertisers bid more aggressively |
| Content creation | Passive consumer | Creates posts, comments | Generates organic content that retains other users |

### Estimated annual ad value by user profile

| User profile | Annual ad value | Notes |
|-------------|----------------|-------|
| Low‑engagement global user | $10–20/yr | Minimal ad exposure |
| Average US user | $40–80/yr | Moderate engagement |
| Highly engaged US user, follows brands | $100–200/yr | Peak e‑commerce demographic |
| US user, 35–54, high income, purchases from ads | $200–400/yr | Finance/luxury brands compete intensely |
| User in India, moderate engagement | $3–8/yr | Lower CPMs due to lower advertiser demand |
| User in Western Europe, high engagement | $60–120/yr | Strong but below US rates |

---

## 4. The Adverse Selection Problem

The users **most likely** to pay for ad removal are disproportionately the users **worth the most** to advertisers:

```mermaid
flowchart LR
    subgraph "Users who hate ads"
        A["Tech‑savvy"]
        B["Higher income"]
        C["Privacy‑conscious"]
        D["Ad‑blocker users"]
    end

    subgraph "Users worth most to advertisers"
        E["Tech‑savvy (high income)"]
        F["Higher income (premium CPMs)"]
        G["Hard to reach (scarce = expensive)"]
        H["Already avoiding ads"]
    end

    A -.->|"same people"| E
    B -.->|"same people"| F
    C -.->|"same people"| G
    D -.->|"same people"| H
```

> [!IMPORTANT]
> Because of adverse selection, the subscription price must be set above the **average** ARPU — closer to what the most valuable users generate. Pricing at or below average ARPU means every subscriber costs you money.

---

## 5. Subscription Tier Design

### Recommended tiers

| Tier | Monthly | Annual (save ~17%) | What's included |
|------|---------|-------------------|-----------------|
| **Free** | $0 | $0 | Full platform access, ads in feed |
| **Alldare+** | **$7.99/mo** | **$79.99/yr** | Ad‑free experience, subscriber badge, early access to new features |
| **Alldare Pro** (creators) | **$14.99/mo** | **$149.99/yr** | Everything in Alldare+ plus analytics dashboard, verified badge, priority support, extended upload limits |

### Pricing rationale

| Factor | Reasoning |
|--------|-----------|
| **Above break‑even for ~70% of users** | At $96/yr, exceeds the ad revenue of most users — only the top ~30% are a net loss |
| **Below the psychological $10 barrier** | $7.99 feels accessible; $9.99+ triggers significantly more hesitation |
| **Competitive positioning** | Cheaper than YouTube Premium ($14), X Premium+ ($16), Meta ad‑free ($13) |
| **Annual discount drives retention** | $79.99/yr locks users in, reduces churn, improves cash flow predictability |
| **Room to increase later** | Starting lower and raising price is far easier than starting high and cutting |
| **Pro tier captures creator willingness to pay** | Creators derive income from the platform — they'll pay more for tools that help them grow |

### Regional pricing

| Region | Alldare+ monthly | Alldare+ annual | Rationale |
|--------|-----------------|-----------------|-----------|
| **US / Canada** | $7.99 | $79.99 | Base pricing |
| **Western Europe / UK / AU** | €7.99 / £6.99 | €79.99 / £69.99 | Approximate parity |
| **Latin America** | $2.99 | $29.99 | Lower purchasing power, lower ad CPMs |
| **India / Southeast Asia** | $1.99 | $19.99 | Very low ad CPMs ($3–8 ARPU); subscription still exceeds ad value |
| **Sub‑Saharan Africa** | $0.99 | $9.99 | Ad revenue is minimal; any subscription revenue is a win |

### Family plan (future consideration)

| Plan | Price | Members | Per‑member cost |
|------|-------|---------|-----------------|
| **Alldare+ Family** | $12.99/mo | Up to 5 | $2.60/member |

Higher total revenue, broader adoption, lower per‑user cost. Standard practice across streaming services.

---

## 6. Conversion Rate Projections

### Industry benchmarks

| Platform | Paid users / Total users | Notes |
|----------|-------------------------|-------|
| YouTube Premium | ~4% | Includes YouTube Music bundle |
| Spotify | ~60% | Audio ads are uniquely disruptive |
| X / Twitter Premium | <1% | Low perceived value |
| Typical social app | **2–5%** | Realistic target range |

### Revenue projections

#### Subscription revenue only

| Active users | Conversion | Subscribers | Monthly price | Annual sub revenue |
|-------------|-----------|-------------|---------------|-------------------|
| 100K | 3% | 3,000 | $7.99 | **$288K** |
| 1M | 3% | 30,000 | $7.99 | **$2.9M** |
| 10M | 4% | 400,000 | $7.99 | **$38.3M** |
| 50M | 4% | 2,000,000 | $7.99 | **$191.8M** |

#### Combined revenue (ads + subscriptions) — US users

| Active users | Ad revenue (free tier, 96–97%) | Subscription revenue (3–4%) | **Total** |
|-------------|-------------------------------|----------------------------|-----------|
| 100K | $3.9M | $288K | **$4.2M** |
| 1M | $38.8M | $2.9M | **$41.7M** |
| 10M | $384M | $38.3M | **$422M** |
| 50M | $1.92B | $191.8M | **$2.1B** |

> [!NOTE]
> Subscription revenue adds approximately **7–10% on top of ad revenue**. It's additive, not a replacement. The primary value of subscriptions is diversifying revenue and deepening user commitment, not replacing ads.

---

## 7. Strategies to Increase Subscription Conversion

| Strategy | How it works | Expected impact |
|----------|-------------|-----------------|
| **Ad load escalation** | Gradually increase ad frequency for free users over time (1‑in‑6 posts → 1‑in‑3). More ads = more motivation to subscribe. | Proven by Instagram, YouTube. Primary conversion driver. |
| **Premium feature bundling** | Ad removal alone is a weak sell. Bundle with features people actually want: analytics, exclusive content, badges. | Increases perceived value without increasing cost. |
| **Free trial** | Give new users 7 days ad‑free. Once experienced, going back feels worse (loss aversion). | YouTube Premium's #1 conversion tool. |
| **Creator revenue share** | "Your subscription directly supports creators you follow." Creates emotional buy‑in beyond just removing ads. | Twitch / Patreon model — strong in creator‑driven platforms. |
| **Annual discount** | 15–17% off for annual billing. Locks users in, reduces churn, improves cash flow. | Industry standard. Churn drops significantly on annual plans. |
| **Degraded ad experience over time** | New users see fewer ads (great first impression). Ad load gradually increases with tenure. Long‑tenured users are more invested and more likely to convert. | Must be subtle — aggressive implementation damages retention. |
| **Social proof** | "12 creators you follow recommend Alldare+" — leverage creator endorsements. | Effective for community‑driven platforms. |

---

## 8. The Privacy‑First Advantage

### Unique brand positioning

Alldare's E2EE messaging and privacy posture create a monetization angle that ad‑dependent platforms cannot credibly claim:

> *"We don't sell your data. We don't track you across the web. Your messages are end‑to‑end encrypted — we can't read them even if we wanted to. If you want an ad‑free experience, pay us directly and we'll remove all ads. If you prefer the free tier, ads are targeted using only your on‑platform activity — never sold to third parties."*

### Why this matters for subscription conversion

| Platform | Can credibly claim "we don't sell your data"? | Ad‑free tier price |
|----------|----------------------------------------------|-------------------|
| Meta | ❌ No (extensive cross‑site tracking) | €12.99/mo (EU‑forced) |
| X | ⚠️ Partially (reduced tracking) | $16/mo |
| TikTok | ❌ No (ByteDance data concerns) | N/A |
| **Alldare** | ✅ Yes (E2EE, on‑platform signals only) | **$7.99/mo** |

Privacy‑conscious users — who are disproportionately high‑income and high‑value — are more likely to pay for a platform that aligns with their values. The E2EE brand isn't just a feature; it's a **trust premium** that justifies subscription pricing.

### On‑platform‑only ad targeting

Even for free users, Alldare's ad targeting should be limited to **on‑platform signals only**:

| Signal used for targeting | Allowed |
|--------------------------|---------|
| Content engagement (likes, follows, watch time) | ✅ |
| Profile demographics (age, location) | ✅ |
| Hashtag and topic interest | ✅ |
| Device type and OS | ✅ |
| Off‑platform browsing (tracking pixels) | ❌ |
| Cross‑app tracking (SDK/fingerprinting) | ❌ |
| Contact list / social graph selling | ❌ |
| Message content (E2EE — technically impossible) | ❌ |

This is a **competitive moat**. As Apple ATT and Google Privacy Sandbox continue restricting cross‑app tracking, platforms that already rely only on on‑platform signals (like Alldare) will be less disrupted than platforms dependent on third‑party data.

---

## 9. Implementation Considerations

### Service architecture

Ad management and subscription billing would require new services:

| Service | Responsibility |
|---------|---------------|
| **`alldare-ads`** (future) | Campaign management, auction engine, ad delivery, pacing, measurement |
| **`alldare-billing`** (future) | Subscription management, payment processing (Stripe / Play Store / App Store), invoicing |
| **`alldare-auth`** (existing) | Store subscription status as part of user claims in JWT |

### Subscription status in the platform

```
# DragonflyDB — fast lookup for ad‑serving decisions
HSET subscription:{userId}
    tier           "plus"          # "free", "plus", "pro"
    expires_at     1756684800      # Unix timestamp
    billing_cycle  "annual"        # "monthly", "annual"

# Check before serving an ad:
# IF subscription:{userId}.tier != "free" → skip ad slot
```

### Payment platforms

| Channel | Payment processor | Revenue share |
|---------|------------------|---------------|
| Web (direct) | **Stripe** | 2.9% + $0.30 per transaction |
| Android (Play Store) | Google Play Billing | 15% (first $1M), then 30% |
| iOS (App Store) | Apple In‑App Purchase | 15% (first $1M), then 30% |

> [!WARNING]
> Apple and Google take a 15–30% cut on in‑app subscriptions. At $7.99/mo, Apple takes $1.20–$2.40. Consider offering a discount for web‑direct signups to incentivize bypassing app store billing. (Note: Apple's policies around this are evolving — legal review needed.)

---

## 10. Open Questions & Future Decisions

| # | Question | Options | Notes |
|---|----------|---------|-------|
| 1 | **Ad‑free only, or bundle with features?** | (a) Ad removal only. (b) Bundle with badge, analytics, early access. | Recommend (b) — features increase perceived value and conversion. |
| 2 | **Creator revenue share from subscriptions?** | Allocate a portion of each subscription to creators the user follows. | Builds loyalty. Twitch model. Complex to implement. |
| 3 | **Regional pricing from launch?** | (a) Single global price. (b) Tiered by region. | Recommend (b) — $7.99 is too much for India but too little for Switzerland. |
| 4 | **Family plan at launch?** | (a) Launch with individual only. (b) Include family plan from day one. | Recommend (a) — add family plan once there's demand signal. |
| 5 | **Free trial duration?** | 3 days, 7 days, or 14 days? | 7 days is the industry standard. Long enough to build habit, short enough to drive urgency. |
| 6 | **Ad load for free tier?** | 1 ad per 6 posts? 1 per 4? 1 per 3? | Start at 1‑in‑6, increase over time as the platform matures. |
| 7 | **Do subscribers still see sponsored creator content?** | Sponsored posts from creators a user follows are native content, not display ads. | Likely yes — creators need to monetize. But label clearly. |
| 8 | **Subscription as gift?** | Allow users to gift Alldare+ to friends? | Good growth mechanic. Low priority for v1. |
| 9 | **Student / nonprofit discount?** | 50% off for verified students? | Builds long‑term loyalty. Standard practice (Spotify, GitHub, etc.). |
| 10 | **Refund policy?** | Pro‑rata refund, or no refunds on annual plans? | App store policies may dictate this. Web‑direct can be more flexible. |

---

## 11. Privacy‑Aligned Ad Network Integration

### Core principle

Alldare's E2EE messaging and privacy‑first brand identity impose a constraint on ad monetisation: **user data must never leave the platform to feed an external behavioural targeting engine**. All ad targeting must be based on on‑platform signals only, and any external network integration must be strictly contextual.

### Ad network tier classification

| Tier | Networks | Data practices | Suitable for Alldare? |
|------|----------|---------------|----------------------|
| **Tier 1 — Genuinely privacy‑respecting** | Kevel (Adzerk), EthicalAds, Carbon Ads, Brave Ads | No user profiling, no cross-app tracking, contextual or on-device only | ✅ Yes |
| **Tier 2 — Contextual mode available** | Google AdSense/AdMob (contextual‑only), Microsoft Advertising (Xandr), Amazon Publisher Services | Behavioural by default but support a clean contextual mode | ✅ Conditionally (contextual mode only, contractually enforced) |
| **Tier 3 — Not acceptable** | Meta Audience Network, AppLovin MAX (behavioural), Unity Ads, IronSource | Extensive cross-app tracking, device fingerprinting, behavioural profiling | ❌ No — contradicts brand promise |

### Primary recommendation: Kevel (Adzerk)

Kevel is an **API-first ad infrastructure platform** — it provides the auction engine, ad delivery, targeting, reporting, and billing tooling, but you own all the data. No user signals leave Alldare's systems.

| Property | Value |
|----------|-------|
| **Model** | API as a service — you build Alldare's own ad network on their stack |
| **Data sharing** | Zero — Alldare retains full ownership of all user data |
| **Targeting** | You define the targeting logic using your own on-platform signals |
| **Revenue share** | None — Kevel charges a platform fee, not a revenue percentage |
| **Used by** | Reddit, Strava, Yelp, Ticketmaster |
| **Privacy posture** | Alldare can truthfully state "we do not share your data with ad networks" |

#### How Kevel integrates

```
User opens feed
      │
      ▼
Alldare ad server calls Kevel Decision API:
  POST https://e-{networkId}.adzerk.net/api/v2
  {
    "placements": [{ "adTypes": [5], "zoneIds": [123] }],
    "user": { "key": "hashed-user-id" },         ← opaque ID only
    "keywords": ["basketball", "sneakers"],        ← on-platform content signals
    "properties": { "region": "US", "device": "mobile" }
  }

      │
      ▼
Kevel runs auction against Alldare's own advertiser campaigns
Returns winning creative + click URL

      │
      ▼
Alldare renders ad — no external JS, no third-party pixels
```

Kevel never receives: real user ID, profile data, interests from external sources, or any cross-session behavioural data beyond what Alldare chooses to include.

### Secondary fill: EthicalAds

When Kevel has no fill (no campaign matches the context), fall back to EthicalAds:

| Property | Value |
|----------|-------|
| **Targeting** | Contextual only — matched to content keywords, no user data |
| **Audience** | Developer / tech-oriented (good fit if Alldare attracts a tech-savvy user base) |
| **Revenue** | ~$1.50–3.00 CPM |
| **Integration** | Simple JavaScript snippet (web) or API call (mobile) |
| **Privacy** | No cookies, no fingerprinting, no user profiles — period |

### Contextual signal strategy

Since Alldare's targeting is contextual, the quality of contextual signals directly determines CPM. Signals to pass to Kevel:

| Signal | Source | Example |
|--------|--------|---------|
| **Content hashtags** | Post tags in the feed slot context | `["#basketball", "#nba"]` |
| **Content category** | Inferred from hashtag taxonomy | `"sports"` |
| **User region** | Coarse geolocation (country / state) | `"US/CA"` |
| **Device type** | Mobile / tablet / desktop | `"mobile"` |
| **Time of day** | Local hour | `"evening"` |
| **Language** | App locale | `"en-US"` |
| **Subscription status** | Alldare+ → no ad slot | `skip` |

**Never passed:** user ID (only an opaque rotating hash), interest graph, follow list, message content, engagement history.

### Phased integration roadmap

| Phase | Ad stack | Revenue estimate | Notes |
|-------|----------|-----------------|-------|
| **v1 — Launch** | Kevel (own campaigns) + EthicalAds fill | $1.50–4 CPM | Contextual only, zero data sharing |
| **v2 — Direct sales** | Kevel + direct-sold brand campaigns | $8–20 CPM | Brands pay premium for guaranteed slots to Alldare's audience |
| **v3 — First-party behavioural** | Internal auction using on-platform signals only | $10–30 CPM | Engagement data improves targeting quality — still no external sharing |
| **v4 — Full internal auction** | Alldare's own RTB engine (see auction design doc) | $15–40 CPM | External networks retained only for remnant fill |

### Privacy audit checklist (before any network integration)

Before enabling any ad network integration, verify:

- [ ] No real user PII (name, email, phone) included in bid requests
- [ ] User IDs are opaque rotating hashes, not persistent identifiers
- [ ] No third-party JavaScript pixels rendered in the ad slot
- [ ] No SDK with cross-app tracking enabled (AppTrackingTransparency / ATT compliant on iOS)
- [ ] Contractual data processing agreement with the network limiting data use to contextual targeting only
- [ ] Network does not resell or syndicate Alldare's audience data to third parties
- [ ] User-facing privacy policy accurately describes what data is shared and for what purpose
