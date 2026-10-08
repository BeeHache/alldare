# Automated RSS/Atom Podcast & Vodcast Syndication (`alldare-podcasts`) — Design Document

> **Document Status:** Master Architecture & Technical Design Document  
> **Target Service:** `alldare-podcasts`  
> **Master References:** [`docs/features/ads_design.md`](file:///home/ben/Projects/alldare/docs/features/ads_design.md) (Audio Ads), [`docs/business/monetization_design.md`](file:///home/ben/Projects/alldare/docs/business/monetization_design.md) (Creator Payouts), [`docs/business/phased_rollout_plan.md`](file:///home/ben/Projects/alldare/docs/business/phased_rollout_plan.md) (Phase 1 Deployment)  

---

## 1. Executive Summary & Core Platform Objectives

The **`alldare-podcasts`** microservice provides universal, open **RSS 2.0** and **Atom 1.0** podcast and video-podcast (vodcast) syndication for the Alldare Platform. It transforms Alldare into a zero-friction distribution hub, allowing creators to upload audio or 4K video posts once to Alldare and automatically syndicate their channel to all global podcast directories (**Apple Podcasts, Spotify, Pocket Casts, Overcast, YouTube Music**).

Deployed as a dedicated, containerized microservice in **Phase 1**, `alldare-podcasts` executes **Strategy B (High-Speed Live Chunked MP3 Streaming Proxy)**: serving universal, monolithic `.mp3` enclosure files directly to third-party podcast apps via a zero-transcode binary stream pipe.

```mermaid
flowchart TD
    Creator["Creator Uploads Audio/Video Post<br/>(alldare-media)"] --> StreamEvent["Publish Event to STREAM_POSTS<br/>(alldare-common)"]

    StreamEvent --> PodService["alldare-podcasts Microservice"]

    PodService --> RSSGen["1. Open RSS 2.0 & Atom 1.0 Generator<br/>(Apple Podcasts iTunes Namespaces)"]
    PodService --> StreamProxy["2. Live Chunked MP3 Streaming Proxy<br/>(GET /stream/{episode_id}.mp3)"]

    RSSGen --> Directories["Syndicate to Apple Podcasts, Spotify, Overcast"]

    Directories -->|"Requests Enclosure URL"| StreamProxy

    StreamProxy --> AdAuction["Query alldare-ads over gRPC<br/>(AdButler Audio / Sponsor Ads)"]

    AdAuction --> StreamPipe["Zero-Transcode Binary Stream Pipe<br/>(Pipes Ad MP3 Bytes + Episode MP3 Bytes from S3 CDN)"]

    StreamPipe --> Listener["Stream Monolithic MP3 to Podcast App<br/>(55% Creator Share / 45% Platform Cut)"]
```

### Key Architectural Goals
- **Phase 1 Availability:** Deployed at launch alongside core microservices (`alldare-api`, `alldare-posts`, `alldare-ads`).
- **Universal Podcast App Compatibility:** Generates open RSS 2.0 XML feeds with full Apple Podcasts / iTunes XML extensions (`<itunes:author>`, `<itunes:duration>`, `<itunes:image>`, `<itunes:category>`).
- **Strategy B Binary Stream Pipe:** Delivers seamless monolithic `.mp3` enclosure streams (`GET /stream/{episode_id}.mp3`) by piping sponsor ad bytes from CDN followed immediately by episode content bytes from DigitalOcean Spaces S3 CDN.
- **Zero Transcode Overhead:** Pours raw binary MP3 frames directly into HTTP chunked response streams without re-encoding audio on the fly.
- **Container Isolation:** Protects core APIs (`alldare-api`) from memory or streaming socket pressure under heavy external podcast downloads.
- **Dynamic Audio Insertion (DAI):** Injects 5-to-15 second audio sponsor spots (pre-roll/post-roll) for unmonetized free-tier listeners, yielding **$15.00–$50.00+ Audio CPMs** (55% creator share / 45% platform cut).

---

## 2. Open RSS 2.0 & Atom 1.0 Specification

### 2.1 Endpoint Routing
* **RSS 2.0 Feed:** `GET /podcasts/shows/{slug}/rss.xml`
* **Atom 1.0 Feed:** `GET /podcasts/shows/{slug}/atom.xml`
* **Direct MP3 Stream Proxy:** `GET /podcasts/stream/{episode_id}.mp3`

### 2.2 Sample Generated RSS 2.0 XML Payload

```xml
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" 
     xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"
     xmlns:atom="http://www.w3.org/2005/Atom"
     xmlns:content="http://purl.org/rss/1.0/modules/content/">
  <channel>
    <title>Ben King - Building Alldare</title>
    <link>https://podcasts.alldare.online/podcasts/shows/building-alldare</link>
    <description>Official podcast stream for Ben King on Alldare.</description>
    <language>en-us</language>
    <copyright>Copyright 2026 Ben King</copyright>
    <atom:link href="https://podcasts.alldare.online/podcasts/shows/building-alldare/rss.xml" rel="self" type="application/rss+xml"/>
    
    <itunes:author>Ben King</itunes:author>
    <itunes:summary>Behind the scenes building decentralized scalable microservices.</itunes:summary>
    <itunes:owner>
      <itunes:name>Ben King</itunes:name>
      <itunes:email>podcasts@alldare.online</itunes:email>
    </itunes:owner>
    <itunes:explicit>no</itunes:explicit>
    <itunes:image href="https://cdn.alldare.online/avatars/benking.jpg"/>
    <itunes:category text="Technology"/>

    <item>
      <title>Building Microservices with Spring Boot 4.x & Java 25</title>
      <itunes:title>Building Microservices with Spring Boot 4.x & Java 25</itunes:title>
      <description>Deep dive into gRPC feed hydration and podcast streaming proxies.</description>
      <pubDate>Wed, 05 Aug 2026 02:00:00 GMT</pubDate>
      <guid isPermaLink="false">post_uuid_123456</guid>
      <link>https://alldare.online/posts/post_uuid_123456</link>
      <enclosure url="https://podcasts.alldare.online/stream/post_uuid_123456.mp3" 
                 length="15420000" 
                 type="audio/mpeg"/>
      <itunes:duration>00:15:30</itunes:duration>
      <itunes:episodeType>full</itunes:episodeType>
      <itunes:explicit>no</itunes:explicit>
    </item>
  </channel>
</rss>
```

---

## 3. High-Speed Live Chunked MP3 Streaming Proxy (Strategy B)

### 3.1 Strategy B Execution Sequence

To ensure 100% compatibility with third-party podcast players while performing real-time Dynamic Audio Insertion (DAI):

```mermaid
sequenceDiagram
    autonumber
    actor Player as Podcast App (Apple Podcasts / Overcast)
    participant Pod as alldare-podcasts Container
    participant Ads as alldare-ads (gRPC)
    participant CDN as DO Spaces CDN (cdn.alldare.online)

    Player->>Pod: GET /podcasts/stream/{episode_id}.mp3
    Pod->>Ads: gRPC getAd(userId="", category="tech")
    Ads-->>Pod: AdResponse(has_winner=true, media_url="https://cdn.alldare.online/ads/sponsor_123.mp3")

    Note over Pod: 1. Write HTTP 200 OK Response Headers (Content-Type: audio/mpeg)
    Pod-->>Player: HTTP 200 OK (Transfer-Encoding: chunked)

    Note over Pod,CDN: 2. Stream Sponsor Ad MP3 Bytes from CDN
    Pod->>CDN: Fetch Ad MP3 Stream
    CDN-->>Pod: Binary MP3 Frame Buffer
    Pod-->>Player: Pipe Ad Binary Bytes

    Note over Pod,CDN: 3. Stream Episode MP3 Bytes from CDN
    Pod->>CDN: Fetch Episode MP3 Stream
    CDN-->>Pod: Binary MP3 Frame Buffer
    Pod-->>Player: Pipe Episode Binary Bytes

    Note over Pod: 4. Telemetry Event
    Pod->>Pod: Publish Impression to stream:ads:impressions
```

### 3.2 Key Technical Guardrails
1. **Zero Re-Encoding:** Audio files are stored on DigitalOcean Spaces in standardized 44.1kHz / 128kbps stereo MP3 format. Binary frame concatenation occurs without invoking CPU-intensive ffmpeg re-encoders during live HTTP requests.
2. **HTTP Range Header Support:** `alldare-podcasts` handles HTTP `Range: bytes=X-Y` requests for seeking and fast-forwarding in external podcast players.
3. **Subscriber Bypass:** When an `Alldare+` subscriber streams an episode, `alldare-podcasts` skips step 2 (sponsor ad piping) and pipes the content MP3 bytes directly from CDN.

---

## 4. Monetization & Unit Economics

### 4.1 Audio Revenue Split (55% Creator Share / 45% Platform Cut)
Audio ads command premium **$15.00 – $50.00+ CPMs** due to high listener attention. Audio ad revenue is processed through **`alldare-financial`** using Alldare's standard revenue split:

$$\text{Creator Payout} = \text{Gross Audio CPM Revenue} \times \mathbf{0.55}$$

$$\text{Platform Margin} = \text{Gross Audio CPM Revenue} \times \mathbf{0.45}$$

### 4.2 Monetization Breakdown Matrix

| Audio Ad Source | Average Audio CPM | Gross Revenue / 10k Listens | 55% Creator Share | 45% Platform Cut |
| :--- | :--- | :--- | :--- | :--- |
| **AdsWizz (Programmatic Audio)** | $20.00 CPM | $200.00 | **$110.00** | $90.00 |
| **Spotify Audience Network (SPAN)** | $25.00 CPM | $250.00 | **$137.50** | $112.50 |
| **Acast Marketplace** | $30.00 CPM | $300.00 | **$165.00** | $135.00 |
| **AdButler Direct Audio Sponsors** | $40.00 CPM | $400.00 | **$220.00** | $180.00 |

---

## 5. Microservice Dependencies & Schema Contract

### 5.1 Protobuf Contract (`podcasts.proto`)
`alldare-podcasts` exposes a lightweight gRPC service for internal status checks:

```protobuf
syntax = "proto3";

package online.alldare.common.grpc;

option java_multiple_files = true;
option java_package = "online.alldare.common.grpc";

service PodcastService {
  rpc GetPodcastFeed (PodcastFeedRequest) returns (PodcastFeedResponse);
}

message PodcastFeedRequest {
  string username = 1;
  string format = 2; // "rss" or "atom"
}

message PodcastFeedResponse {
  string xml_content = 1;
  int32 episode_count = 2;
}
```

---

## 6. Verification & Test Plan

1. **Feed Validation:** Validate generated RSS 2.0 XML using the official **W3C Feed Validation Service** and **Apple Podcasts Feed Validator**.
2. **Streaming Binary Pipe Unit Test:** Verify `GET /podcasts/stream/{episode_id}.mp3` returns `HTTP 200 OK` with `Content-Type: audio/mpeg` and valid combined byte stream length.
3. **JaCoCo Coverage:** Maintain **>= 80% test coverage** across `alldare-podcasts` service handlers.
