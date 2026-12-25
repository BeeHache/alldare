# End‑to‑End Encrypted Messaging — Design Document

> [!NOTE]
> This is an **architectural design document**, not an implementation plan. It captures protocol choices, data models, client integration strategies, and open questions so the design is ready when implementation begins.

---

## 1. Goals & Non‑Goals

### Goals
- Add **1:1 and group direct messaging** to the Harborline platform
- All message content is **end‑to‑end encrypted** — the server never sees plaintext
- Support **both clients**: Angular web UI and Kotlin Multiplatform mobile app
- Leverage **Valkey 8.0 & Apache Kvrocks** (and Redpanda at scale) as the backing data stores
- Support **multi‑device** usage (phone + web simultaneously)
- Handle **offline delivery** (store‑and‑forward)

### Non‑Goals (for v1)
- Encrypted voice/video calls
- Federated messaging with external platforms
- Server‑side message search (impossible with E2EE by design)
- Groups larger than 1,000 members (Sender Keys is efficient up to ~1K; MLS would be needed beyond that)

---

## 2. Cryptographic Protocol

### 1:1 Messaging — Signal Protocol (X3DH + Double Ratchet)

```mermaid
sequenceDiagram
    participant Alice
    participant Server
    participant Bob

    Note over Bob: Bob registers and uploads<br/>public key bundle
    Bob->>Server: Upload (IdentityKey, SignedPreKey, OneTimePreKeys)

    Note over Alice: Alice wants to message Bob
    Alice->>Server: GET /v1/keys/{bobId}
    Server-->>Alice: Bob's public key bundle

    Note over Alice: X3DH key agreement<br/>(generates shared secret)
    Alice->>Alice: Derive root key + chain keys

    Alice->>Server: POST /v1/messages (ciphertext + X3DH header)
    Server->>Bob: Push ciphertext via WebSocket / inbox stream

    Note over Bob: Bob performs X3DH<br/>with Alice's header
    Bob->>Bob: Derive same shared secret
    Bob->>Bob: Decrypt message

    Note over Alice,Bob: Double Ratchet begins —<br/>new key per message
```

| Component | Algorithm | Purpose |
|-----------|-----------|---------|
| Identity Key | Ed25519 | Long‑lived signing key; proves user identity |
| Signed Pre‑Key | X25519 | Medium‑lived DH key; rotated monthly |
| One‑Time Pre‑Keys | X25519 | Ephemeral; consumed once per new session |
| Root / Chain Keys | HKDF‑SHA‑256 | Key derivation for the Double Ratchet |
| Message Encryption | AES‑256‑CBC + HMAC‑SHA‑256 | Symmetric encryption of each message |
| Ratchet DH | X25519 | New DH exchange embedded in every message for forward secrecy |

### Group Messaging — Sender Keys

```mermaid
flowchart LR
    subgraph "One‑time setup (pairwise E2EE)"
        A["Alice generates<br/>Sender Key"] -->|"encrypted via<br/>Double Ratchet"| B["Bob receives<br/>Alice's Sender Key"]
        A -->|"encrypted via<br/>Double Ratchet"| C["Carol receives<br/>Alice's Sender Key"]
        A -->|"encrypted via<br/>Double Ratchet"| D["Dave receives<br/>Alice's Sender Key"]
    end

    subgraph "Every message (O(1) encrypt)"
        A2["Alice encrypts<br/>ONCE with<br/>her Sender Key"] --> S["Kvrocks / Redpanda<br/>group stream"]
        S --> B2["Bob decrypts<br/>with Alice's<br/>Sender Key"]
        S --> C2["Carol decrypts"]
        S --> D2["Dave decrypts"]
    end
```

| Event | Action |
|-------|--------|
| **Member joins** | Existing members send their current Sender Keys to the new member via pairwise E2EE. The new member generates and distributes their own Sender Key. New member **cannot** read history. |
| **Member leaves / removed** | All remaining members **rotate** their Sender Keys and redistribute. The removed member's old keys become useless for future messages. |
| **Sender Key chain exhaustion** | After N messages (configurable, e.g., 2000), the sender rotates their Sender Key and redistributes. |

### Why Sender Keys over MLS?

| Criterion | Sender Keys | MLS (RFC 9420) |
|-----------|-------------|----------------|
| Complexity | Low — builds on existing Double Ratchet | High — TreeKEM, proposals, commits, epochs |
| Encrypt cost | O(1) per message | O(1) per message |
| Member change cost | O(N) pairwise distributions | O(log N) tree update |
| Forward secrecy | Per‑sender chain ratchet | Full tree‑based PCS |
| Sweet spot | Groups ≤ 1,000 | Groups 1,000+ |
| Used by | WhatsApp, Signal | Wire, Matrix |
| **Recommendation** | **Start here** | Migrate later if needed |

---

## 3. New Service: `harborline-messaging`

### Responsibilities

| Responsibility | Description |
|----------------|-------------|
| **Key bundle CRUD** | Store/serve users' **public** identity keys, signed pre‑keys, and one‑time pre‑key pools |
| **Message routing** | Accept ciphertext from senders, store in Kvrocks / Redpanda, push to recipients |
| **Conversation management** | Create/list 1:1 and group conversations, manage membership |
| **WebSocket gateway** | Persistent connections for real‑time message delivery, typing indicators, presence |
| **Offline delivery** | Store‑and‑forward for users not currently connected |

### What the server explicitly does NOT do

- Decrypt any message content
- Store private keys or symmetric session keys
- Perform any operation that requires knowledge of plaintext
- Log or inspect message content

### Service boundaries

```mermaid
flowchart TB
    Client["Client (Web / Mobile)"] -->|"TLS"| GW["API Gateway<br/>(harborline-web)"]
    GW -->|"HTTP + WS"| MSG["harborline-messaging<br/>(NEW)"]
    GW -->|"HTTP"| AUTH["harborline-auth"]
    GW -->|"HTTP"| PROF["harborline-profiles"]

    MSG -->|"RESP"| DFD["Valkey & Kvrocks"]
    MSG -->|"Stream event"| STATS["harborline-statistics<br/>(message count metrics)"]

    subgraph "Backing Stores"
        DFD --- KB["Key Bundles<br/>(Valkey HASH)"]
        DFD --- OTP["One‑Time Pre‑Keys<br/>(Valkey LIST)"]
        DFD --- INB["Message Inboxes<br/>(Kvrocks STREAM)"]
        DFD --- GRP["Group Data<br/>(Valkey SET + HASH)"]
        DFD --- PRS["Presence<br/>(Valkey KEY + TTL)"]
        DFD --- PS["Typing / Receipts<br/>(Valkey PUB/SUB)"]
    end
```

---

## 4. Valkey & Kvrocks Data Model

### Key Bundles (public keys only)

```
HSET keybundle:{userId}
    identity_key       <bytes>     # Ed25519 public key
    signed_pre_key     <bytes>     # X25519 public key
    signed_pre_key_sig <bytes>     # Signature over signed_pre_key
    updated_at         <timestamp>
```

### One‑Time Pre‑Keys

```
# Upload (client pushes a batch of ~100 keys)
LPUSH otpk:{userId} <key1> <key2> <key3> ...

# Consume (atomic — guarantees exactly‑once use)
LPOP otpk:{userId}

# Check remaining count (client tops up when low)
LLEN otpk:{userId}
```

### 1:1 Conversations

```
# Conversation metadata
HSET convo:{convoId}
    type            "direct"
    participant_a   <userId>
    participant_b   <userId>
    created_at      <timestamp>

# User's conversation list
SADD user_convos:{userId} <convoId1> <convoId2> ...

# Message stream (ciphertext only)
XADD msgs:{convoId} *
    sender       <userId>
    device_id    <deviceId>
    ciphertext   <bytes>
    msg_type     "signal"         # or "sender_key" for groups
```

### Group Conversations

```
# Group metadata
HSET group:{groupId}
    name_ciphertext  <bytes>      # group name encrypted with group info key
    creator          <userId>
    created_at       <timestamp>

# Group membership
SADD group_members:{groupId} <userId1> <userId2> ...

# User's group list (subset of user_convos)
SADD user_groups:{userId} <groupId1> <groupId2> ...

# Group message stream (single ciphertext per message)
XADD group_msgs:{groupId} *
    sender       <userId>
    device_id    <deviceId>
    ciphertext   <bytes>          # encrypted with sender's Sender Key
    msg_type     "sender_key"
```

### Presence & Ephemeral Events

```
# Presence (TTL heartbeat — 30s)
SET presence:{userId} 1 EX 30

# Typing indicator (pub/sub, no persistence)
PUBLISH typing:{convoId} <userId>

# Read receipt (pub/sub, no persistence)
PUBLISH receipts:{convoId} {"reader": "<userId>", "up_to": "<messageId>"}
```

### Memory Management

| Strategy | Implementation |
|----------|----------------|
| **Message TTL** | `XTRIM msgs:{convoId} MINID <30‑days‑ago‑timestamp>` via periodic cleanup |
| **Stream cap** | `XADD ... MAXLEN ~ 5000` to soft‑cap per‑conversation history |
| **Pre‑key cleanup** | Client monitors `LLEN otpk:{userId}` and uploads fresh batches when count drops below 25 |
| **Presence auto‑expire** | Built‑in via `EX 30` TTL |

---

## 5. Client Integration — Angular Web UI

### Architecture inside the browser

```mermaid
flowchart TB
    subgraph "Main Thread"
        UI["Chat Components"] <-->|"Observables"| SVC["MessagingService"]
        SVC <-->|"postMessage"| WK["Crypto Web Worker"]
        SVC <-->|"WebSocket"| WS["wss://api.harborline.social/ws"]
    end

    subgraph "Web Worker"
        WK --- SIG["libsignal‑client<br/>(WASM)"]
        WK <-->|"read/write"| IDB["Encrypted IndexedDB"]
    end

    subgraph "IndexedDB (encrypted with master key)"
        IDB --- IK["Identity Key Pair"]
        IDB --- SS["Session Ratchet States"]
        IDB --- SK["Sender Keys (groups)"]
        IDB --- MC["Decrypted Message Cache"]
    end
```

### Why a Web Worker?

- **No UI jank**: X3DH handshake and ratchet operations involve multiple EC scalar multiplications; offloading to a Worker keeps the main thread responsive
- **Isolation**: Private key material lives in the Worker's memory space, reducing accidental exposure
- **WASM performance**: `libsignal-client` compiled to WASM runs at near‑native speed inside the Worker

### Key storage & protection

```
Master Key derivation:
  User password ──► PBKDF2 (600,000 iterations, SHA‑256) ──► 256‑bit AES‑GCM key

  OR (preferred):
  WebAuthn / Passkey ──► PRF extension ──► 256‑bit AES‑GCM key

All IndexedDB values are AES‑256‑GCM encrypted with this master key.
Private keys never exist unencrypted outside of Worker memory.
```

### Worker ↔ Service communication

| Direction | Message type | Payload |
|-----------|-------------|---------|
| Service → Worker | `encrypt` | `{ recipientId, deviceId, plaintext }` |
| Worker → Service | `encrypted` | `{ recipientId, ciphertext }` |
| Service → Worker | `decrypt` | `{ senderId, ciphertext }` |
| Worker → Service | `decrypted` | `{ senderId, plaintext, timestamp }` |
| Service → Worker | `create_session` | `{ recipientId, keyBundle }` |
| Worker → Service | `session_ready` | `{ recipientId }` |
| Service → Worker | `rotate_sender_key` | `{ groupId }` |
| Worker → Service | `sender_key_rotated` | `{ groupId, distributionMessage }` |

### Angular service pattern

```typescript
@Injectable({ providedIn: 'root' })
export class MessagingService {
  private ws!: WebSocket;
  private cryptoWorker!: Worker;

  readonly incomingMessages$ = new Subject<DecryptedMessage>();
  readonly connectionState$ = new BehaviorSubject<'connected'|'disconnected'>('disconnected');

  constructor() {
    // Per AGENTS.md: no HTTP in constructors — defer to microtask
    queueMicrotask(() => this.init());
  }

  private init(): void {
    this.cryptoWorker = new Worker(
      new URL('./crypto.worker', import.meta.url)
    );

    this.cryptoWorker.onmessage = ({ data }) => {
      switch (data.type) {
        case 'decrypted':
          this.incomingMessages$.next(data.message);
          break;
        case 'encrypted':
          this.ws.send(JSON.stringify(data.envelope));
          break;
      }
    };

    this.connectWebSocket();
  }
}
```

---

## 6. Client Integration — Kotlin Multiplatform Mobile

### Library

`libsignal-client` provides official Kotlin/JVM bindings (Rust core via JNI).

### Key storage

| Platform | Store | Protection |
|----------|-------|------------|
| Android | Android Keystore (hardware‑backed TEE / StrongBox) | Keys are non‑exportable; crypto ops happen inside the secure element |
| iOS | Keychain Services (Secure Enclave) | Similar hardware‑backed protection |

### Shared module structure

```
:shared
  ├── messaging/
  │   ├── SignalSessionManager.kt    # Wraps libsignal-client
  │   ├── SenderKeyManager.kt       # Group key distribution
  │   ├── MessageRepository.kt      # Messaging API interaction via REST/WS
  │   └── CryptoKeyStore.kt         # expect/actual for Android Keystore / iOS Keychain
```

---

## 7. Multi‑Device Support

Each physical device has its own **identity key pair** and independent ratchet state.

### Device registration flow

```mermaid
sequenceDiagram
    participant Phone as Phone (existing)
    participant Server
    participant Laptop as Web Browser (new)

    Laptop->>Laptop: Generate new identity key pair
    Laptop->>Server: Register device (public identity key)
    Server->>Phone: "New device wants to link"

    Phone->>Laptop: QR code scan (contains phone's identity key fingerprint)
    Phone->>Laptop: Transfer account verification (signed by phone's identity key)

    Note over Phone,Laptop: Both devices now registered.<br/>Each has independent ratchet state.
```

### Sending to a multi‑device user

The **sender** encrypts the message once per recipient **device**:

```
Alice sends to Bob (who has 2 devices):
  → encrypt(plaintext, Bob‑phone‑session) → ciphertext_1
  → encrypt(plaintext, Bob‑laptop‑session) → ciphertext_2
  → POST both ciphertexts to server
```

For **group messages** (Sender Keys), each device has the sender's Sender Key, so the single ciphertext works for all devices — no per‑device fan‑out needed.

---

## 8. Encrypted Media in Messages

```mermaid
flowchart LR
    A["Client encrypts<br/>media file with<br/>random AES key"] -->|"upload ciphertext"| M["harborline‑media<br/>(stores encrypted blob)"]
    M -->|"returns media_url"| A
    A -->|"E2EE message contains:<br/>media_url + AES key + SHA‑256 hash"| B["Recipient"]
    B -->|"download ciphertext<br/>from media_url"| M
    B -->|"decrypt with<br/>AES key from message"| B2["View media"]
```

| Field in E2EE message | Purpose |
|----------------------|---------|
| `media_url` | CDN URL of the encrypted blob |
| `media_key` | Random 256‑bit AES key used to encrypt the file |
| `media_hash` | SHA‑256 of the ciphertext (integrity check before decrypting) |
| `media_type` | MIME type (e.g., `image/jpeg`, `video/mp4`) |
| `thumbnail_ciphertext` | Inline encrypted thumbnail for preview |

The server and CDN only ever store **encrypted blobs**. The decryption key travels inside the E2EE message.

---

## 9. UX Considerations

| Scenario | User‑facing behavior |
|----------|---------------------|
| **First message to a user** | Transparent — X3DH handshake happens automatically. No user action required. |
| **Key verification** | Chat info screen shows a **Safety Number** (hash of both identity keys). Users can compare in person or via another channel. |
| **New device linked** | System message: *"You linked a new device."* Contacts see: *"Ben's security code changed."* |
| **Member removed from group** | System message: *"Alice was removed. Encryption keys were updated."* (Sender Key rotation is automatic.) |
| **Decryption failure** | Banner: *"This message couldn't be decrypted."* + button: *"Reset secure session"* |
| **Logout** | Decrypted message cache is wiped. Encrypted private keys remain in IndexedDB (re‑unlocked on next login with password/passkey). |
| **Account deletion** | All key bundles, pre‑keys, and stored ciphertexts are purged from Valkey and Kvrocks. |
| **Disappearing messages** | Per‑conversation toggle. Server applies TTL to stream entries; clients delete local copies on timer. |

---

## 10. Security Properties Summary

| Property | How it's achieved |
|----------|-------------------|
| **Confidentiality** | AES‑256 encryption; only participants hold keys |
| **Forward secrecy** | Double Ratchet derives new keys per message; compromising today's key doesn't reveal past messages |
| **Post‑compromise recovery** | New DH ratchet step in every message; a compromised session self‑heals |
| **Authentication** | Ed25519 identity keys; Safety Numbers for manual verification |
| **Integrity** | HMAC‑SHA‑256 on every ciphertext |
| **Server zero‑knowledge** | Server stores only ciphertext, public keys, and membership sets |
| **Deniability** | Signal Protocol provides cryptographic deniability — messages can't be provably attributed to the sender by a third party |

---

## 11. Open Questions & Future Decisions

| # | Question | Options | Notes |
|---|----------|---------|-------|
| 1 | **Message history on new devices?** | (a) No history (Signal approach) — most secure. (b) Encrypted backup to cloud storage (WhatsApp approach). (c) Peer‑to‑peer transfer from existing device. | Recommend (a) for v1. |
| 2 | **Maximum group size?** | Sender Keys scales well to ~1,000. Beyond that, consider MLS. | Start with a 256‑member cap. |
| 3 | **Pre‑key replenishment threshold?** | Client uploads new batch when count drops below N. | Suggest N = 25, batch size = 100. |
| 4 | **Signed pre‑key rotation interval?** | Monthly? Weekly? | Monthly is standard (Signal uses ~monthly). |
| 5 | **Disappearing message timer options?** | 30s, 5m, 1h, 24h, 7d, 30d? | Match Signal's options. |
| 6 | **Read receipts — optional?** | Some users prefer privacy. | Make them opt‑out per user. |
| 7 | **Key backup mechanism for web?** | Password‑derived key (PBKDF2) vs. Passkey (WebAuthn PRF)? | Prefer Passkey where supported; fall back to password. |
| 8 | **Reactions / replies on encrypted messages?** | Reactions are small payloads — encrypt them the same way. | Straightforward extension. |
| 9 | **Message editing / deletion?** | Edit = new encrypted message with `replaces: <msgId>`. Delete = tombstone event. | Both travel through the same E2EE channel. |
| 10 | **Notification content on push?** | Content‑free: "You have a new message" (preserves E2EE). Or decrypt on device and show preview. | Recommend content‑free for iOS/Android push; decrypt‑on‑device for foreground. |

---

## 12. Dependencies & Libraries

| Platform | Library | Purpose |
|-----------|---------|---------|
| Android / KMP | `org.signal:libsignal-client` | Signal Protocol (X3DH, Double Ratchet, Sender Keys) |
| Android | Android Keystore API | Hardware‑backed private key storage |
| Web (Angular) | `libsignal-client` (WASM build) | Same protocol, browser‑compatible |
| Web | Web Crypto API (`crypto.subtle`) | PBKDF2 key derivation, AES‑GCM for IndexedDB encryption |
| Web | Web Workers API | Off‑main‑thread crypto operations |
| Server (Java) | None — server is crypto‑unaware | Server only routes opaque ciphertext |
| Server | Spring WebSocket (`spring-websocket`) | Real‑time message delivery |
| Server | Valkey & Kvrocks | Key bundles, presence cache, and persistent inbox streams |
