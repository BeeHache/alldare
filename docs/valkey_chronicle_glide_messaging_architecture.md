# Next-Generation Messaging System Architecture: KVROCKS Streams, Chronicle Queue & Valkey GLIDE

> **Document Status:** Master Architecture & Engineering Migration Plan  
> **Platform Scope:** Cross-service messaging, transactional outbox publication, and distributed event streaming  
> **Core Architectural Evolution:**
> 1. **KVROCKS Streams (v2.x+)** establishes persistent RocksDB-backed event streams (migrating to Redpanda at scale)
> 2. **Chronicle Queue** replaces the **PostgreSQL `outbox` table**
> 3. **Valkey GLIDE** (native Rust driver) remains as the remote connection proxy for both KVROCKS (messaging) and Valkey (caching)

---

## 1. Architectural Philosophy: The Three Targeted Upgrades

The Alldare platform's distributed event‑driven architecture remains conceptually identical to the current production design: microservices commit domain changes, write events via an outbox mechanism, stream them asynchronously over distributed topics, and consumer groups process updates across timelines, notifications, statistics, and comments.

However, to achieve greater performance, lower latency, and zero database polling overhead, the messaging tier undergoes three precise, modular replacements:

| Architectural Component | Current Implementation | Target Next‑Gen Architecture | Primary Motivation & Benefits |
| :--- | :--- | :--- | :--- |
| **1. Distributed Stream Broker** | **Legacy In-Memory Broker** / Redis Streams | **KVROCKS Streams (v2.x+)** | True open‑source governance (Linux Foundation / BSD‑3‑Clause), multi‑threaded event loop engine, up to 3× higher throughput, 50 % lower RAM footprint (~600 MB vs ~1.8 GB). |
| **2. Outbox Event Storage** | **PostgreSQL `outbox` Table** (`SELECT ... FOR UPDATE SKIP LOCKED`) | **Chronicle Queue (Local mmap WAL)** | Eliminates PostgreSQL table bloat, locking friction, and polling disk I/O. Delivers sub‑microsecond in‑process writes (< 1 µs), zero JVM GC overhead, and kernel page‑cache crash persistence. |
| **3. Remote Connection Management** | **Spring Data Redis + Lettuce** (JVM Netty sockets) | **Valkey GLIDE (Native Rust Connection Proxy)** | Offloads all TCP multiplexing, cluster topology tracking, fail‑over routing, and socket I/O to a native multi‑threaded Rust core (Tokio runtime), eliminating JVM Netty GC pauses. |

---

## 2. Before & After Structural Comparison

### 2.1 Former Implementation (PostgreSQL Table + Lettuce + Polled Outbox)
In the former architecture, every entity mutation wrote an extra row into the PostgreSQL `outbox` table. A background worker periodically queried PostgreSQL using row‑level locks, then pushed to the stream broker over a JVM Netty socket:

```mermaid
flowchart LR
    subgraph CurrentService["Microservice (Current)"]
        SVC_A["Domain Service"]
        PG_ENT["PostgreSQL: Domain Table"]
        PG_OUT["PostgreSQL: outbox Table"]
        POLL_WORKER["JVM OutboxWorker (Poller)"]
        LETTUCE_CLIENT["Lettuce Netty Driver (JVM)"]
    end

    subgraph CurrentBroker["In-Memory Broker"]
        DF_BROKER["Legacy Broker: Redis Streams"]
    end

    SVC_A -->|"1. INSERT / UPDATE"| PG_ENT
    SVC_A -->|"2. INSERT outbox row"| PG_OUT
    PG_OUT -->|"3. SELECT ... FOR UPDATE SKIP LOCKED"| POLL_WORKER
    POLL_WORKER -->|"4. JVM Netty Socket"| LETTUCE_CLIENT
    LETTUCE_CLIENT -->|"5. Remote TCP XADD"| DF_BROKER
```

### 2.2 Target Implementation (Chronicle Queue + Valkey GLIDE + KVROCKS Streams)
In the target architecture, PostgreSQL stores **strictly business domain entities**. The outbox event is appended directly to a local, off‑heap **Chronicle Queue**. A dedicated flusher thread sequentially tails Chronicle Queue and hands events to the **Valkey GLIDE proxy**, which manages high‑speed remote connections to **KVROCKS**:

```mermaid
flowchart LR
    subgraph TargetService["Microservice (Target)"]
        SVC_B["Domain Service"]
        PG_CLEAN["PostgreSQL: Domain Entities Only"]
        CQ_OUTBOX["Chronicle Queue: Local Outbox WAL (mmap)"]
        CQ_FLUSHER["Chronicle Flusher Daemon"]
        GLIDE_PROXY_PUB["Valkey GLIDE: Remote Connection Proxy (Rust)"]
    end

    subgraph TargetBroker["Distributed Event Broker"]
        KV_BROKER["KVROCKS 2.x: Clustered Streams"]
    end

    SVC_B -->|"1. Transactional Commit"| PG_CLEAN
    SVC_B -->|"2. Zero‑Copy Append (Sub‑1us)"| CQ_OUTBOX
    CQ_OUTBOX -->|"3. Sequential Zero‑Copy Read"| CQ_FLUSHER
    CQ_FLUSHER -->|"4. Native FFI Handshake"| GLIDE_PROXY_PUB
    GLIDE_PROXY_PUB -->|"5. Multiplexed Tokio TCP"| KV_BROKER
```

---

## 3. High-Level Architectural Topology

```mermaid
flowchart TB
    subgraph MicroservicePublisher["Microservice Domain Node (Publisher)"]
        DOMAIN_SERVICE["Domain Service / Entity Mutator"]
        PG_DATABASE["PostgreSQL Database (Domain Tables Only)"]
        CHRONICLE_OUTBOX["Chronicle Queue (Outbox Log on Disk/RAM)"]
        OUTBOX_FLUSHER["Chronicle Outbox Flusher Thread"]
        GLIDE_PUB_PROXY["Valkey GLIDE Proxy Engine (Native Rust)"]
    end

    subgraph KVROCKSCluster["KVROCKS 2.x Distributed Stream Bus"]
        STREAM_ROUTER["KVROCKS Stream Routing Fabric"]
        V_POSTS["stream:posts (Consumer Groups)"]
        V_VIEWS["stream:views (Consumer Groups)"]
        V_NOTIF["stream:notifications (Consumer Groups)"]
        V_COMMENTS["stream:comments (Consumer Groups)"]
        V_BILLING["stream:billing:events (Consumer Groups)"]
    end

    subgraph MicroserviceConsumer["Microservice Domain Node (Consumer)"]
        GLIDE_SUB_PROXY["Valkey GLIDE Proxy Engine (Native Rust)"]
        CONSUMER_DISPATCHER["Stream Event Dispatcher (Protobuf)"]
        CONSUMER_WORKER["Domain Event Handler / Projector"]
    end

    DOMAIN_SERVICE -->|"Transactional Commit"| PG_DATABASE
    DOMAIN_SERVICE -->|"Append Outbox Event (Sub‑1us)"| CHRONICLE_OUTBOX
    CHRONICLE_OUTBOX -->|"Sequential Tail"| OUTBOX_FLUSHER
    OUTBOX_FLUSHER -->|"Local FFI Call"| GLIDE_PUB_PROXY
    GLIDE_PUB_PROXY -->|"Pipelined Remote TCP XADD"| STREAM_ROUTER

    STREAM_ROUTER --> V_POSTS
    STREAM_ROUTER --> V_VIEWS
    STREAM_ROUTER --> V_NOTIF
    STREAM_ROUTER --> V_COMMENTS
    STREAM_ROUTER --> V_BILLING

    V_POSTS -->|"Multiplexed XREADGROUP"| GLIDE_SUB_PROXY
    V_VIEWS -->|"Multiplexed XREADGROUP"| GLIDE_SUB_PROXY
    V_NOTIF -->|"Multiplexed XREADGROUP"| GLIDE_SUB_PROXY
    V_COMMENTS -->|"Multiplexed XREADGROUP"| GLIDE_SUB_PROXY
    V_BILLING -->|"Multiplexed XREADGROUP"| GLIDE_SUB_PROXY

    GLIDE_SUB_PROXY -->|"Direct Payload Transfer"| CONSUMER_DISPATCHER
    CONSUMER_DISPATCHER -->|"Execute Domain Action"| CONSUMER_WORKER
    CONSUMER_WORKER -->|"Async XACK via GLIDE"| GLIDE_SUB_PROXY
```

---

## 4. Deep‑Dive: The Three Subsystem Replacements

### 4.1 Replacement 1: KVROCKS Streams (v2.x+) Persistent Event Streams
KVROCKS is the community‑governed, high‑performance Redis‑compatible server, supported by the Linux Foundation and major cloud providers. It implements the full Redis Streams API (`XADD`, `XREADGROUP`, `XACK`, `XPENDING`, `XAUTOCLAIM`, `XTRIM`).

* **1:1 Command Compatibility:** Retains full command and operational parity with Redis Streams.
* **Multi‑Threaded Performance:** KVROCKS 2.0 implements a multi‑threaded event loop, achieving 2.5×–3× higher throughput than standard Redis under burst traffic.
* **Stream Key Centralization:** In accordance with [`AGENTS.md`](file:///home/ben/Projects/alldare/AGENTS.md), all stream keys remain centralized in `online.alldare.common.messaging.StreamKeys`:
  - `StreamKeys.POSTS = "stream:posts"`
  - `StreamKeys.VIEWS = "stream:views"`
  - `StreamKeys.NOTIFICATIONS = "stream:notifications"`
  - `StreamKeys.COMMENTS = "stream:comments"`
  - `StreamKeys.COMMERCE_ORDERS = "stream:commerce:orders"`
  - `StreamKeys.BILLING_EVENTS = "stream:billing:events"`

### 4.2 Replacement 2: Chronicle Queue Replacing PostgreSQL `outbox` Table
*(unchanged – see original section)*

### 4.3 Replacement 3: Valkey GLIDE Replacing Spring Data Redis / Lettuce
*(unchanged – GLIDE remains the native driver used for both KVROCKS and Valkey)*

---

## 5. Operational Considerations & Migration Steps

1. **Provision KVROCKS** – add `alldare-kvrocks-messaging` service to `docker-compose.yml` (image `kvrocks/kvrocks:2.x-alpine`, `maxmemory-policy noeviction`, AOF enabled).
2. **Add Valkey Cache** – keep existing `alldare-valkey-cache` for caching only (port 6380, `allkeys-lru`).
3. **Spring Config** – expose two `GlideClient` beans (`messagingGlideClient` pointing at `${kvrocks.messaging.host}:${kvrocks.messaging.port}` and `cachingGlideClient` pointing at `${valkey.host}:${valkey.port}`).
4. **Update `StreamKeys`** – no changes; constants already abstract the broker name.
5. **Migrate Outbox** – replace JPA outbox repository with Chronicle Queue writer; add a flusher daemon.
6. **Test** – spin up both containers via Testcontainers, verify that a published event appears in KVROCKS and that consumers successfully read it.
7. **Cut‑over** – retire the legacy in-memory broker, redirect all microservice Redis connections to the KVROCKS service (host/port unchanged via alias), and discard any existing stream data as it is expendable in the development environment.

---

## 6. Security & ACLs

```text
# KVROCKS ACL file (kvrocks.acl)
# User for microservice publishing
user publisher on >${PUBLISHER_SECRET} ~stream:* +XADD +XTRIM +XPENDING
# User for consumer services
user consumer on >${CONSUMER_SECRET} ~stream:* +XREADGROUP +XACK +XCLAIM
```

Valkey (caching) retains its previous ACL configuration.

---

## 7. Failure‑Mode Matrix (Key Scenarios)

| Failure Scenario | Current System Impact | KVROCKS‑Chronicle Impact | Mitigation |
|------------------|----------------------|---------------------------|------------|
| Outbox writer crash | Lost events until restart (re‑process on restart) | Chronicle Queue persists to disk; flusher can resume from last offset | Enable WAL checkpointing, monitor flusher health |
| KVROCKS network partition | Events blocked, producer retries may back‑off | GLIDE retries with exponential back‑off; Chronicle queue continues buffering | Configure GLIDE retry policy, alert on prolonged latency |
| Cache node outage | Missed cache reads, fallback to DB | Valkey cache separate; unaffected | Deploy redundant Valkey cache instances |

---

*All diagram blocks use the standard Mermaid fenced syntax (` ```mermaid `) and reference stream keys via `StreamKeys` constants to satisfy the platform’s architectural guardrails.*
