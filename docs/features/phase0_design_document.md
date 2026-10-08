# Alldare Platform — Phase 0: Alldare Publisher Master Architecture & Technical Design Document

> **Document Status:** Authoritative Engineering Design & Implementation Specification  
> **Product Identity:** Alldare Publisher (Standalone Creator Publishing & Open RSS Syndication Engine)  
> **Master References:** [`docs/business/phased_rollout_plan.md`](file:///home/ben/Projects/alldare/docs/business/phased_rollout_plan.md), [`docs/features/podcast_design.md`](file:///home/ben/Projects/alldare/docs/features/podcast_design.md), [`docs/business/monetization_design.md`](file:///home/ben/Projects/alldare/docs/business/monetization_design.md), [`docs/features/ads_design.md`](file:///home/ben/Projects/alldare/docs/features/ads_design.md), [`docs/infrastructure/deployment_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/deployment_design.md)

---

## 1. Executive Summary & Alldare Publisher Objectives

The **Phase 0 Release** of the Alldare Platform is branded and launched as **Alldare Publisher**, establishing a high-performance **Podcast & Vodcast Publishing Studio** and **Open RSS 2.0 / Atom 1.0 Syndication Engine** prior to the full Phase 1 social feed rollout. 

Phase 0 allows content creators to record and edit audio or video podcasts using their preferred editing suites (**CapCut, Descript, Audacity, Premiere Pro, GarageBand**), import raw `.mp3` or `.mp4` assets into the Alldare Media Library, configure rich iTunes XML metadata, and syndicate feeds to global podcast directories (**Apple Podcasts, Spotify, Podcast Index, Overcast, Pocket Casts**).

```mermaid
flowchart TD
    Creator["Creator Desktop / Mobile App"] --> EdgeGateway["alldare-gateway<br/>(OpenResty Edge Ingress & Lua JWT)"]
    
    EdgeGateway -->|UI & Studio SPA| WebUI["alldare-phase0-ui<br/>(Angular 19 Signal SPA @ Port 4200)"]
    EdgeGateway -->|Protected API| PodService["alldare-podcasts<br/>(RSS 2.0 / Atom 1.0 Engine @ Port 8089)"]
    EdgeGateway -->|Media Uploads| MediaService["alldare-media<br/>(GPU Transcoding & Media Library @ Port 8081)"]
    
    PodService -->|1. Generate RSS Feeds| RSSOut["Public RSS 2.0 & Atom XML"]
    PodService -->|2. Strategy B Stream Proxy| AudioStream["Monolithic MP3/MP4 Stream Pipe"]
    
    RSSOut --> Directories["Global Directories<br/>(Apple Podcasts, Spotify, Listen Notes)"]
    AudioStream --> Listeners["Third-Party Podcast Apps & Web Players"]
```

### Key Phase 0 Engineering Objectives
- **Zero-Friction Creator Import:** Ingest finalized `.mp3` audio and `.mp4` video files into a dedicated Media Library with automated audio track extraction from video files.
- **Full iTunes & Apple Podcasts XML Compliance:** Generate RSS 2.0 and Atom 1.0 feeds adhering strictly to Apple Podcasts iTunes XML namespaces (`<itunes:author>`, `<itunes:duration>`, `<itunes:image>`, `<itunes:explicit>`).
- **Strategy B Zero-Transcode Binary Stream Proxy:** Deliver high-speed chunked MP3 streaming (`GET /podcasts/stream/{episode_id}.mp3`) with Dynamic Audio Injection (DAI) pre-roll sponsor ad piping.
- **Alldare Creator Pro SaaS Monetization:** Included with `Alldare Creator Pro` ($14.99/mo), bundling S3 media storage, open RSS syndication, 95% store payout, and ClickHouse telemetry.
- **Managed Publisher Network & Ownership Transfer:** Automatically syndicate shows under Alldare's Publisher Network with 1-click tokenized ownership claiming for Spotify for Podcasters and Apple Podcast Connect.

### 1.1 Four Primary Public Interface Vectors & Known Local Hosts

Public users, podcast applications, mobile clients, and external aggregators interface with Phase 0 through four distinct entry vectors mapped across **4 Known Local Domains** (`alldare.local`, `api.alldare.local`, `podcasts.alldare.local`, `cdn.alldare.local`):

```
┌─────────────────────────────────────────────────────────────────────────────────────────────┐
│ PHASE 0 PUBLIC INTERFACE VECTORS & KNOWN HOST MAPPING                                       │
├──────────────────┬───────────────────────────────┬──────────────────────┬───────────────────┤
│ Interface Vector │ Consumer & Target Audience    │ Local Host (.local)  │ Prod Host (.online│
├──────────────────┼───────────────────────────────┼──────────────────────┼───────────────────┤
│ 1. Web UI (SPA)  │ Creators, Publishers, Admins  │ alldare.local        │ alldare.online    │
│                  │ (Angular 19 Signal SPA)       │                      │                   │
├──────────────────┼───────────────────────────────┼──────────────────────┼───────────────────┤
│ 2. REST API      │ Web SPA, Mobile Apps (KMP),   │ api.alldare.local    │ api.alldare.online│
│    Gateway       │ Third-Party API Integrations  │                      │                   │
├──────────────────┼───────────────────────────────┼──────────────────────┼───────────────────┤
│ 3. Feeds & Web   │ Apple Podcasts, Spotify,      │ podcasts.alldare.local podcasts.alldare.  │
│    Landing Pages │ Listeners, RSS Aggregators    │                      │ online            │
├──────────────────┼───────────────────────────────┼──────────────────────┼───────────────────┤
│ 4. S3 Media CDN  │ Web Players, Mobile App CDN,  │ cdn.alldare.local    │ cdn.alldare.online│
│    Delivery      │ Global Edge Caching Network   │                      │                   │
└──────────────────┴───────────────────────────────┴──────────────────────┴───────────────────┘
```

1. **`alldare.local` — Web UI Portal (`alldare-phase0-ui`):** Single Page Application serving creator workflows (publishing episodes, Media Library file uploads, show metadata settings, slideshow vodcast creation, and channel settings).
2. **`api.alldare.local` — REST API Gateway (`alldare-gateway`):** Authenticated JSON APIs providing OpenAPI contracts for shows, episodes, S3 media uploads, identity, and directory claim tokens.
3. **`podcasts.alldare.local` — Public Syndication Feeds, Audio Streams & Landing Pages:** Unauthenticated public endpoints serving Open RSS 2.0 XML, Atom 1.0 XML, Strategy B chunked MP3 binary streams with DAI ad insertion, and public web show landing pages.
4. **`cdn.alldare.local` — S3 Media CDN Delivery Network (DigitalOcean Spaces CDN):** Direct binary asset CDN delivering podcast artwork (`.jpg`/`.png`), raw audio tracks (`.mp3`), transcoded 1080p/4K vodcast videos (`.mp4`), and creator avatars edge-cached globally to minimize latency and server load.

---

## 2. Platform Architecture & Service Topology

The Phase 0 architecture consists of decoupled microservices and client applications orchestrated via Docker Compose:

### 2.1 Component Mapping

| Component Directory | Service Name | Tech Stack | Responsibility |
| :--- | :--- | :--- | :--- |
| [`./alldare-gateway`](file:///home/ben/Projects/alldare/alldare-gateway) | `alldare-gateway` | OpenResty (Nginx + Lua) | Edge ingress proxy, SSL termination, dynamic CORS header filter, and Lua JWT verification (`verify_jwt.lua`). |
| [`./alldare-phase0-ui`](file:///home/ben/Projects/alldare/alldare-phase0-ui) | `alldare-phase0-ui` | Angular 19 (Signals SPA) | Studio Creator Portal, Media Library picker, Episode Publisher, Show Settings, and Profile Management. |
| [`./alldare-podcasts`](file:///home/ben/Projects/alldare/alldare-podcasts) | `alldare-podcasts` | Java 25 / Spring Boot 4.x | RSS 2.0 & Atom 1.0 XML generator, Strategy B binary streaming proxy, and directory claim token verification. |
| [`./alldare-media`](file:///home/ben/Projects/alldare/alldare-media) | `alldare-media` | Java 25 / Spring Boot 4.x | Media asset ingestion, S3 storage provisioner, and background audio track extraction queues. |
| [`./alldare-auth`](file:///home/ben/Projects/alldare/alldare-auth) | `alldare-auth` | Java 25 / Spring Boot 4.x | OAuth2 / OIDC authentication provider, token signing, and user identity lifecycle. |
| [`./alldare-profiles`](file:///home/ben/Projects/alldare/alldare-profiles) | `alldare-profiles` | Java 25 / Spring Boot 4.x | Creator profiles, show ownership metadata, and social graph links. |
| [`./alldare-ads`](file:///home/ben/Projects/alldare/alldare-ads) | `alldare-ads` | Java 25 / Spring Boot 4.x | Phase 1 AdButler gRPC-to-REST proxy for Dynamic Audio Injection (DAI) sponsor ad fill. |

---

## 3. Data Model & Database Specification

All Phase 0 datastores run on PostgreSQL 16 using `java.util.UUID` primary keys and UTC `TIMESTAMP WITH TIME ZONE` fields.

```mermaid
erDiagram
    creator_profiles {
        uuid id PK
        varchar username
        varchar email
        varchar author_name
        varchar avatar_url
        timestamp created_at
    }

    podcast_shows {
        uuid id PK
        uuid creator_id FK "FK to creator_profiles.id"
        varchar title
        varchar slug
        text description
        varchar category
        varchar author_name
        varchar email
        varchar cover_image_url
        boolean is_explicit
        boolean is_public
        timestamp created_at
    }

    podcast_episodes {
        uuid id PK
        uuid show_id FK "FK to podcast_shows.id"
        varchar title
        text description
        varchar media_url
        varchar media_type
        bigint duration_seconds
        bigint file_size_bytes
        int episode_number
        int season_number
        boolean is_draft
        timestamp published_at
        timestamp created_at
    }

    media_assets {
        uuid id PK
        uuid creator_id FK "FK to creator_profiles.id"
        varchar title
        varchar original_name
        varchar media_type
        varchar cdn_url
        bigint duration_seconds
        bigint file_size_bytes
        varchar status
        timestamp created_at
    }

    podcast_syndication {
        uuid id PK
        uuid show_id FK "FK to podcast_shows.id"
        varchar directory_name
        varchar status
        varchar directory_show_url
        varchar claim_url
        varchar claim_token
        boolean is_managed_by_platform
        boolean is_claimed_by_creator
        timestamp claimed_at
        timestamp updated_at
    }

    creator_profiles ||--o{ podcast_shows : "owns"
    creator_profiles ||--o{ media_assets : "uploads"
    podcast_shows ||--o{ podcast_episodes : "contains"
    podcast_shows ||--o{ podcast_syndication : "syndicates"
```

---

## 4. Frontend Studio Workspace Architecture (`alldare-phase0-ui`)

The frontend application ([`alldare-phase0-ui`](file:///home/ben/Projects/alldare/alldare-phase0-ui)) is built as an Angular 19 Single Page Application using **Signal-based state management** and **Tailwind CSS**.

### 4.1 Layout Standards & Grid Alignment
- **Centered Layout Grid:** The top navigation header, sub-header tab bar, and main content cards are strictly aligned inside a centered container grid column (`max-w-5xl mx-auto px-4 sm:px-6 py-8`).
- **Responsive Navigation:** Top header displays creator identity (`@username`), channel title, quick action links (`View Web Page ↗`, `Copy RSS Feed`), and logout controls.

```mermaid
flowchart TD
    DefaultRoute["Default Route: /studio/:slug"] --> PublishTab["Publish Episode Tab"]
    
    subgraph Step1["Step 1: Select Media Asset"]
        SelectMedia["Select Asset from Media Library"]
    end
    
    subgraph Step2["Step 2: Episode Metadata & Details"]
        EnterMeta["Enter Episode Title & Show Notes"] --> SaveDraft["Save Episode as Draft"]
        EnterMeta --> PublishLive["Publish Episode Live to RSS"]
    end

    PublishTab --> Step1
    Step1 --> Step2

    PublishTab --> MediaLibTab["Media Library Tab"]
    PublishTab --> SettingsTab["Show Settings Tab"]

    subgraph MediaWorkflows["Media Library Workflows"]
        UploadMedia["Upload Raw MP3 / MP4 Files"] --> ExtractAudio["Async Audio Track Extraction"]
    end

    MediaLibTab --> UploadMedia

    subgraph SettingsMatrix["Show Settings Workflows"]
        MetadataForm["Primary: Title, Slug, Description Form"] --> SyndicationEndpoints["Secondary: RSS & Web Endpoints"]
        SyndicationEndpoints --> DirectoryOwnership["Tertiary: Directory Ownership Transfer"]
    end

    SettingsTab --> MetadataForm
```

### 4.2 Studio Feature Tabs

1. **Publish Episode Tab:**
   - **Step 1:** Select a pre-uploaded media asset from the Media Library or trigger a new upload. Displays empty Media Library hero card when zero assets exist.
   - **Step 2:** Configure episode title, description show notes, season/episode numbers, and toggle draft mode vs. live feed publishing.
2. **Media Library Tab:**
   - Upload raw audio (`.mp3`, `.wav`, `.flac`) and video (`.mp4`, `.mov`) files.
   - Includes asynchronous audio extraction toggle to automatically strip audio tracks from video uploads and store them as standalone `.mp3` assets.
3. **Slideshow Vodcast Builder Tab:**
   - Combine static episode cover graphics with raw MP3 audio to construct a 1080p MP4 vodcast suitable for video podcast syndication.
4. **Show Settings Tab:**
   - **Primary Form:** Show title, URL slug, description, author name, contact email.
   - **Syndication Endpoints:** Truncated, copyable RSS 2.0 XML feed URL and public Web Landing Page URL.
   - **Directory Matrix:** Status indicators for Apple Podcasts, Spotify, and Podcast Index with 1-click tokenized ownership transfer modals.
5. **Episode Catalog Tab:**
   - Manage published episodes and draft queue with quick actions to publish live or revert to draft status.
6. **DAI & Creator Pro ($14.99/mo) Tab:**
   - Manage sponsor ad injection settings and subscription tier features.

---

## 5. Open RSS 2.0 & Atom 1.0 Syndication Engine (`alldare-podcasts`)

The [`alldare-podcasts`](file:///home/ben/Projects/alldare/alldare-podcasts) microservice provides universal feed generation and streaming proxy capabilities.

### 5.1 Endpoints & Routing

```
GET /podcasts/shows/{slug}/rss.xml      -> Open RSS 2.0 XML Feed
GET /podcasts/shows/{slug}/atom.xml     -> Open Atom 1.0 XML Feed
GET /podcasts/stream/{episode_id}.mp3   -> Strategy B Chunked MP3 Streaming Proxy
GET /podcast/{slug}/rss.xml             -> Ingress Rewritten Feed Endpoint
```

### 5.2 Strategy B Zero-Transcode Binary Stream Pipe

To minimize CPU overhead and latency during massive podcast downloads, `alldare-podcasts` streams audio using **Strategy B**:

```mermaid
sequenceDiagram
    autonumber
    actor Listener as Podcast App / Listener
    participant Gateway as alldare-gateway
    participant PodService as alldare-podcasts
    participant AdsService as alldare-ads
    participant CDN as DO Spaces S3 CDN

    Listener->>Gateway: GET /podcasts/stream/ep123.mp3
    Gateway->>PodService: Forward Stream Request
    PodService->>AdsService: Query Audio Ad Spot (gRPC / REST)
    AdsService-->>PodService: Return Sponsor Ad Bytes URL (e.g. ad_pre_roll.mp3)
    
    Note over PodService: Strategy B Zero-Transcode Binary Stream Pipe
    PodService->>CDN: Fetch Ad MP3 Chunk
    CDN-->>PodService: Ad Bytes
    PodService-->>Listener: Pipe Ad Chunks (HTTP 200 Chunked)
    
    PodService->>CDN: Fetch Main Episode MP3 Chunk
    CDN-->>PodService: Main Episode Bytes
    PodService-->>Listener: Pipe Main Episode Chunks directly to Socket
```

---

## 6. Infrastructure, Deployment & Operational Commands

### 6.1 Option C Production Stack Configuration
- **Operating Cost:** **~$79.48 / month** (Single 8GB DigitalOcean Droplet + Managed Postgres 16 + DO Spaces S3 CDN).
- **Break-Even Threshold:** **315 active users**.

### 6.2 Workspace Bootstrap & Build Execution

To initialize and deploy the Phase 0 local environment:

```bash
# 1. Initialize local workspace submodules
./setup-workspace.sh

# 2. Build Angular SPA bundle
cd alldare-phase0-ui && npm run build

# 3. Build & launch Phase 0 Docker stack
cd ../
docker compose -f alldare-infrastructure/docker/docker-compose.phase0.local.yml build --no-cache web
docker compose -f alldare-infrastructure/docker/docker-compose.phase0.local.yml up -d
```

---

## 7. Security, CORS & Verification Compliance

1. **OpenResty CORS:** Whitelists `https://*.alldare.local` and `https://*.alldare.online` for cross-origin SPA requests.
2. **Lua JWT Verification:** Protected API endpoints (`/api/v1/podcasts`, `/api/v1/storage`) execute `/etc/nginx/lua/verify_jwt.lua` before forwarding requests to microservices.
3. **PCI Compliance:** Payments for `Creator Pro` ($14.99/mo) are tokenized exclusively via Stripe Connect (`cus_xxx` / `pm_xxx`). No raw PII or credit card data is logged or stored.
