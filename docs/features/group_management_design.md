# Group Management — Design Document

> [!NOTE]
> This is an **architectural design document**, not an implementation plan. It captures data models, role hierarchies, API contracts, media integration, and open questions so the design is ready when implementation begins.

---

## 1. Goals & Non‑Goals

### Goals
- Allow any user to **create and own a group**
- Implement a **tiered role system** with delegatable privileges
- Support three **group visibility types**: public, private, secret
- Integrate **group media** cleanly with the existing `harborline-media` permission model (Unix-style bits + `groupId` already in `FileMetadata`)
- Tie group membership into **E2EE group messaging** as the authoritative source of truth
- Keep `harborline-profiles` as the single owner of group identity and membership

### Non‑Goals (for v1)
- Group-level content feeds (handled by `harborline-feeds` reacting to group membership events)
- Group moderation queues / reported content (future)
- Paid / gated groups (future — connects to `harborline-billing`)
- Group analytics dashboards (handled by `harborline-statistics` reacting to stream events)

---

## 2. Service Ownership

Groups are a **feature of `harborline-profiles`**. Groups are fundamentally a social graph construct — a named, structured collection of users with roles — which already lives in profiles.

```mermaid
flowchart TB
    Client -->|"HTTP"| GW["API Gateway<br/>(harborline-web)"]
    GW -->|"Group CRUD<br/>Membership"| PROF["harborline-profiles<br/>(group authority)"]
    GW -->|"Media upload URL<br/>Media download URL"| MEDIA["harborline-media<br/>(storage authority)"]

    PROF -->|"stream:groups events"| MSG_BROKER["Kvrocks / Redpanda"]
    MEDIA -->|"Membership check<br/>(SISMEMBER)"| VALKEY["Valkey 8.0"]

    MSG_BROKER -->|"group events"| FEEDS["harborline-feeds<br/>(fan-out)"]
    MSG_BROKER -->|"group events"| MSG["harborline-messaging<br/>(E2EE key rotation)"]
    MSG_BROKER -->|"group events"| STATS["harborline-statistics<br/>(metrics)"]
```

---

## 3. Group Types

| Type | Who can join | Discoverable in search | Content visible to non-members |
|------|-------------|----------------------|-------------------------------|
| **Public** | Anyone (one-click join) | ✅ Yes | ✅ Yes |
| **Private** | Invite or approved join request | ✅ Yes (name/description only) | ❌ No |
| **Secret** | Invite only (via link or direct add) | ❌ No | ❌ No |

---

## 4. Role Hierarchy & Privileges

```
OWNER
  └── ADMIN         (assigned by owner)
        └── MODERATOR   (assigned by owner or admin)
              └── MEMBER
```

**Core rule:** you can only act on roles **strictly below your own**. An Admin cannot promote another user to Admin — only the Owner can.

### Permission matrix

| Action | Member | Moderator | Admin | Owner |
|--------|:------:|:---------:|:-----:|:-----:|
| View group content | ✅ | ✅ | ✅ | ✅ |
| Post in group | ✅* | ✅ | ✅ | ✅ |
| Upload media to group | ✅* | ✅ | ✅ | ✅ |
| Delete **own** media | ✅ | ✅ | ✅ | ✅ |
| Delete **any member's** media | ❌ | ✅ | ✅ | ✅ |
| Pin media in gallery | ❌ | ✅ | ✅ | ✅ |
| Add members | ❌ | ✅ | ✅ | ✅ |
| Remove members | ❌ | ✅† | ✅ | ✅ |
| Approve join requests | ❌ | ✅ | ✅ | ✅ |
| Create invite links | ❌ | ✅ | ✅ | ✅ |
| Revoke invite links | ❌ | ❌ | ✅ | ✅ |
| Promote to Moderator | ❌ | ❌ | ✅ | ✅ |
| Promote to Admin | ❌ | ❌ | ❌ | ✅ |
| Demote Moderators/Members | ❌ | ❌ | ✅ | ✅ |
| Demote Admin | ❌ | ❌ | ❌ | ✅ |
| Edit group info (name, description) | ❌ | ❌ | ✅ | ✅ |
| Change group avatar / banner | ❌ | ❌ | ✅ | ✅ |
| Set upload permission policy | ❌ | ❌ | ✅ | ✅ |
| Change group type (public/private) | ❌ | ❌ | ❌ | ✅ |
| Transfer ownership | ❌ | ❌ | ❌ | ✅ |
| Delete group | ❌ | ❌ | ❌ | ✅ |
| View audit log | ❌ | ❌ | ✅ | ✅ |

*\* Subject to group's upload permission policy (see §7)*
*† Moderators can only remove Members, not Moderators or Admins*

---

## 5. Data Model (`harborline-profiles` PostgreSQL)

```sql
-- The group itself
CREATE TABLE groups (
    id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    handle              VARCHAR(50) UNIQUE NOT NULL,    -- @cooking-with-alice
    display_name        VARCHAR(100) NOT NULL,
    description         TEXT,
    avatar_media_id     UUID,                           -- ref to harborline-media file_metadata.id
    banner_media_id     UUID,                           -- ref to harborline-media file_metadata.id
    type                VARCHAR(10) NOT NULL CHECK (type IN ('public','private','secret')),
    upload_policy       VARCHAR(25) NOT NULL            -- who can upload media
                        DEFAULT 'ALL_MEMBERS'
                        CHECK (upload_policy IN (
                            'ALL_MEMBERS',
                            'MODERATORS_AND_ABOVE',
                            'ADMINS_AND_ABOVE',
                            'OWNER_ONLY'
                        )),
    owner_id            UUID NOT NULL,
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    member_count        INT NOT NULL DEFAULT 1          -- denormalized; updated via trigger
);

-- Membership + role
CREATE TABLE group_members (
    group_id            UUID NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
    user_id             UUID NOT NULL,
    role                VARCHAR(12) NOT NULL
                        CHECK (role IN ('owner','admin','moderator','member')),
    invited_by          UUID,                           -- userId who added them
    joined_at           TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (group_id, user_id)
);

CREATE INDEX idx_group_members_user ON group_members (user_id);

-- Join requests (private groups)
CREATE TABLE group_join_requests (
    id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id            UUID NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
    user_id             UUID NOT NULL,
    message             TEXT,
    requested_at        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    status              VARCHAR(10) DEFAULT 'pending'
                        CHECK (status IN ('pending','approved','denied')),
    reviewed_by         UUID,
    reviewed_at         TIMESTAMPTZ,
    UNIQUE (group_id, user_id)
);

-- Invite links
CREATE TABLE group_invites (
    id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id            UUID NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
    created_by          UUID NOT NULL,
    token               VARCHAR(32) UNIQUE NOT NULL,    -- URL-safe random token
    max_uses            INT,                            -- NULL = unlimited
    uses                INT NOT NULL DEFAULT 0,
    expires_at          TIMESTAMPTZ,                    -- NULL = never
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    revoked             BOOLEAN NOT NULL DEFAULT FALSE
);

-- Audit log
CREATE TABLE group_audit_log (
    id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id            UUID NOT NULL,
    actor_id            UUID NOT NULL,
    action              VARCHAR(30) NOT NULL,
    -- Examples: member_added, member_removed, role_changed, group_created,
    --           group_deleted, info_updated, media_deleted, invite_created
    target_user_id      UUID,
    old_value           JSONB,
    new_value           JSONB,
    occurred_at         TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_group_audit_log_group ON group_audit_log (group_id, occurred_at DESC);
```

---

## 6. Valkey 8.0 — Fast Lookups

The hot-path operations (membership checks, role checks, ad-serving slot suppression for group content) must not hit PostgreSQL on every request.

```
# Membership set (O(1) check)
SADD  group_members:{groupId}  {userId}
SREM  group_members:{groupId}  {userId}
SISMEMBER group_members:{groupId}  {userId}  → 0 or 1

# Role lookup (used by harborline-media for permission checks)
HSET  group_role:{groupId}:{userId}  role  "moderator"
HGET  group_role:{groupId}:{userId}  role

# Group metadata cache (avoids DB hit on every feed/search render)
HSET  group:{groupId}
    display_name    "Cooking with Alice"
    handle          "cooking-with-alice"
    type            "public"
    upload_policy   "ALL_MEMBERS"
    member_count    1423
    avatar_url      "https://cdn.harborline.social/public/groups/..."
TTL: 3600s (invalidated on any group update)

# User's group list (for sidebar / navigation)
SADD  user_groups:{userId}  {groupId}
```

---

## 7. Media Integration with `harborline-media`

> [!IMPORTANT]
> `harborline-media` already implements a Unix-style permission model (`ownerRead`, `ownerWrite`, `groupRead`, `groupWrite`, `worldRead`) and already has a `groupId` column on `file_metadata`. The design builds on these existing primitives rather than duplicating them.

### 7.1 S3 Key Structure

A new group-scoped path segment is added to the existing prefix scheme:

| Content | S3 key pattern | CDN accessible? |
|---------|---------------|-----------------|
| Regular user media (existing) | `public/{authorId}/{uuid}{ext}` | ✅ Direct CDN |
| Regular private media (existing) | `private/{authorId}/{uuid}{ext}` | ❌ Presigned only |
| **Group media (public group)** | `public/groups/{groupId}/{authorId}/{uuid}{ext}` | ✅ Direct CDN |
| **Group media (private/secret group)** | `private/groups/{groupId}/{authorId}/{uuid}{ext}` | ❌ Presigned only |
| **Group avatar (public group)** | `public/groups/{groupId}/avatar{ext}` | ✅ Direct CDN |
| **Group avatar (private/secret group)** | `private/groups/{groupId}/avatar{ext}` | ❌ Presigned only |
| **Group banner** | Same pattern as avatar | — |

The `private/groups/{groupId}/` prefix allows `listFiles("private/groups/{groupId}/")` to enumerate all group assets without a separate index table.

### 7.2 FileMetadata flags for group assets

When a file is uploaded in a group context, its `FileMetadata` row is created with:

| Field | Value | Meaning |
|-------|-------|---------|
| `ownerId` | uploading user's UUID | Who uploaded it |
| `groupId` | group's UUID | Which group it belongs to |
| `groupRead` | `true` | Any group member can download |
| `groupWrite` | `true` | Owner of the file can replace/delete (moderators+ also can via service logic) |
| `worldRead` | `true` (public group) / `false` (private/secret) | CDN vs presigned delivery |

### 7.3 Group membership check in `harborline-media`

The existing `getDownloadUrl` has a TODO for group checks. The implementation should:

```
1. File has groupRead=true and groupId set
2. Check Valkey: SISMEMBER group_members:{groupId} {requestingUserId}
3. If hit → issue presigned URL (or CDN URL if worldRead=true)
4. If miss (key not cached) → gRPC call to harborline-profiles to verify membership
5. If not a member → AccessDeniedException
```

This keeps cross-service calls off the hot path for cached membership data.

### 7.4 Upload permission enforcement

Before issuing a presigned upload URL for a group context, `harborline-media` must verify the requesting user satisfies the group's `upload_policy`:

```
upload_policy       Minimum role required to upload
─────────────────────────────────────────────────────
ALL_MEMBERS         member
MODERATORS_AND_ABOVE moderator
ADMINS_AND_ABOVE    admin
OWNER_ONLY          owner
```

The check is: `HGET group_role:{groupId}:{userId} role` → compare against policy.

### 7.5 Deletion permission fix

The current controller checks `fileName.startsWith(currentUserId.toString())` — this breaks for group paths. The fix is to look up `FileMetadata` by `s3Key` and:

- Allow deletion if `ownerId == requestingUserId` (always)
- Allow deletion if requesting user's role in the group is `moderator` or above (group content moderation)
- Deny all others

### 7.6 Presigned URL request additions

The existing `GET /api/v1/storage/presigned-url` needs two optional parameters:

| New param | Type | Purpose |
|-----------|------|---------|
| `groupId` | UUID | Associates upload with a group; triggers group key path + permission check |
| `purpose` | String | `"avatar"` or `"banner"` — triggers admin-only check and fixed key path |

### 7.7 Group media listing endpoint

A new endpoint on `harborline-media`:

```
GET /api/v1/storage/group-media/{groupId}
    ?type=image|video|file      (optional filter)
    ?uploadedBy={userId}        (optional filter)
    ?pinned=true|false          (optional filter)
    ?page=0&size=50

→ 200 List<UserMediaResponse>
→ 403 if requesting user is not a group member
```

Backed by a query on `file_metadata WHERE group_id = {groupId}` — no new table needed, the column already exists.

### 7.8 `MediaUploadEvent` extension

The existing event is post-centric (`postId`). For group media not tied to a post, add an optional `groupId` field:

```java
public record MediaUploadEvent(
    UUID postId,        // nullable — present for post attachments
    UUID groupId,       // nullable — present for group gallery uploads
    String objectKey,
    String contentType,
    Long size,
    List<Record> records
) { ... }
```

Consumers (`harborline-statistics`, `harborline-feeds`) check which field is populated to route the event correctly.

---

## 8. REST API (`harborline-profiles`)

### Group CRUD

```
POST   /v1/groups                               Create group (any authenticated user)
GET    /v1/groups/{handle}                      Get group info
PATCH  /v1/groups/{groupId}                     Edit group info (admin+)
DELETE /v1/groups/{groupId}                     Delete group (owner only)
GET    /v1/groups?query=cooking&type=public     Search/discover groups
GET    /v1/me/groups                            List groups the caller belongs to
```

### Membership

```
POST   /v1/groups/{groupId}/join                Join (public) or request to join (private)
DELETE /v1/groups/{groupId}/leave               Leave group (any member except owner)
GET    /v1/groups/{groupId}/members             List members with roles (member+)
POST   /v1/groups/{groupId}/members             Add a member directly (moderator+)
DELETE /v1/groups/{groupId}/members/{userId}    Remove a member (moderator+, role-restricted)
PATCH  /v1/groups/{groupId}/members/{userId}    Change a member's role (owner/admin)
```

### Ownership

```
POST   /v1/groups/{groupId}/transfer-ownership  { "newOwnerId": "uuid" }  (owner only)
```

### Join Requests

```
GET    /v1/groups/{groupId}/join-requests           List pending (moderator+)
PATCH  /v1/groups/{groupId}/join-requests/{id}      { "action": "approve"|"deny" }
```

### Invite Links

```
POST   /v1/groups/{groupId}/invites             Create invite link (moderator+)
GET    /v1/groups/{groupId}/invites             List active links (admin+)
DELETE /v1/groups/{groupId}/invites/{id}        Revoke link (admin+)
GET    /v1/invite/{token}                       Resolve invite (public, no auth)
POST   /v1/invite/{token}/join                  Join via link (authenticated)
```

### Audit Log

```
GET    /v1/groups/{groupId}/audit-log           Paginated audit history (admin+)
```

---

## 9. Event Stream — `stream:groups`

Published by `harborline-profiles` to Apache Kvrocks streams whenever group state changes. Other services subscribe.

```
XADD stream:groups * 
    event_type      "member_added"
    group_id        <uuid>
    group_type      "public"
    actor_id        <uuid>
    target_id       <uuid>           # affected user (if applicable)
    role            "moderator"      # new role (for role changes)
    timestamp       <iso8601>
```

### Event types and consumers

| Event | `harborline-feeds` | `harborline-messaging` | `harborline-statistics` | `harborline-media` |
|-------|:--------------:|:------------------:|:--------------------:|:---------------:|
| `group_created` | — | Provision E2EE conversation | Increment group count | — |
| `member_added` | Begin fan-out of group content to new member | Distribute Sender Keys | Track join | Invalidate membership cache |
| `member_removed` | Stop fan-out | Rotate Sender Keys for remaining members | Track leave | Invalidate membership cache |
| `role_changed` | — | — | — | Invalidate role cache |
| `group_deleted` | Remove group content from feeds | Archive E2EE conversation | Track deletion | — |
| `group_type_changed` | Update feed visibility rules | — | — | Trigger S3 key migration (public ↔ private prefix) |

---

## 10. E2EE Messaging Integration

The E2EE group conversation in `harborline-messaging` is **subordinate** to the group in `harborline-profiles`:

| Responsibility | Owner |
|----------------|-------|
| Who is in the group | `harborline-profiles` (source of truth) |
| Sender Key distribution | `harborline-messaging` (reacts to `stream:groups` events) |
| Message storage & delivery | `harborline-messaging` |
| Membership enforcement | `harborline-profiles` |

```mermaid
sequenceDiagram
    participant P as harborline-profiles
    participant S as stream:groups
    participant M as harborline-messaging

    P->>S: XADD member_added { groupId, userId }
    S->>M: Consumer reads event
    M->>M: Fetch new member's key bundle
    M->>M: Distribute all existing Sender Keys to new member<br/>(via their pairwise E2EE session)
    M->>M: Notify new member's devices of group conversation

    Note over P,M: On member_removed:
    P->>S: XADD member_removed { groupId, userId }
    S->>M: Consumer reads event
    M->>M: Rotate all remaining members' Sender Keys
    M->>M: Redistribute new keys via pairwise sessions
```

---

## 11. Group Media Gallery

Each group exposes a **browsable media archive** — served by `harborline-media` querying `file_metadata WHERE group_id = ?`.

### Access rules

| Group type | Who can view the gallery |
|------------|-------------------------|
| Public | Anyone (public files served via CDN) |
| Private | Members only (signed URLs issued after membership check) |
| Secret | Members only (signed URLs issued after membership check) |

### Pinning

Moderators+ can pin up to **20** media items to the top of the gallery. Pinned items are tracked in a lightweight table in `harborline-profiles` (not `harborline-media`, since it's a social graph concern):

```sql
CREATE TABLE group_pinned_media (
    group_id        UUID NOT NULL,
    media_id        UUID NOT NULL,           -- file_metadata.id
    pinned_by       UUID NOT NULL,
    pinned_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (group_id, media_id)
);
```

### Storage quotas (future consideration)

| Group tier | Storage quota |
|------------|--------------|
| Free group | 1 GB across all member uploads |
| Harborline+ group | 10 GB |
| Harborline Pro group | 100 GB |

Enforced by summing `file_metadata` sizes for a given `group_id` before issuing a new presigned upload URL.

---

## 12. Group Avatar & Banner

Both are managed via `harborline-media`. The upload flow:

```mermaid
sequenceDiagram
    participant Client
    participant Profiles as harborline-profiles
    participant Media as harborline-media
    participant S3

    Client->>Profiles: PATCH /v1/groups/{groupId} (request avatar update)
    Profiles->>Profiles: Verify caller is admin+
    Profiles->>Media: GET /api/v1/storage/presigned-url<br/>?groupId={groupId}&purpose=avatar&extension=.jpg
    Media->>Media: Verify caller is admin+ for group
    Media->>Media: Generate key: public/groups/{groupId}/avatar.jpg
    Media-->>Profiles: { uploadUrl, fileName }
    Profiles-->>Client: { uploadUrl, fileName }

    Client->>S3: PUT {uploadUrl} (direct upload — no proxy)
    Client->>Media: PATCH /api/v1/storage/metadata/{id}<br/>{ worldRead: true, groupId: groupId }
    Client->>Profiles: PATCH /v1/groups/{groupId}<br/>{ avatarMediaId: mediaId }
    Profiles->>Profiles: Update group record
    Profiles->>Valkey: Invalidate group:{groupId} cache
```

---

## 13. Changes Required to Existing Services

### `harborline-media`

| Change | Priority | Details |
|--------|----------|---------|
| Implement group membership check in `getDownloadUrl` | **High** | Replace the TODO with Valkey `SISMEMBER` check + gRPC fallback |
| Add group-scoped S3 key generation | **High** | `generateGroupFileName(groupId, authorId, extension, isPublic)` |
| Add `groupId` + `purpose` params to presigned URL endpoint | **High** | Needed for group uploads and avatar/banner |
| Fix deletion permission for group paths | **High** | Metadata lookup instead of filename prefix check |
| Add `GET /api/v1/storage/group-media/{groupId}` | **Medium** | Query `file_metadata WHERE group_id = ?` |
| Extend `MediaUploadEvent` with optional `groupId` | **Medium** | Enables statistics and feed routing |
| Add upload policy enforcement | **Medium** | Check role before issuing presigned URL |

### `harborline-common`

| Change | Priority | Details |
|--------|----------|---------|
| Add `StreamKeys.GROUPS` constant | **High** | For the new `stream:groups` event channel |
| Add `GroupEvent` DTO | **High** | Shared event contract for all group stream events |
| Extend `MediaUploadEvent` with `groupId` | **Medium** | Shared event schema change |

---

## 14. Open Questions & Future Decisions

| # | Question | Options | Notes |
|---|----------|---------|-------|
| 1 | **Maximum group size?** | 256 members (Sender Keys), 1,000, unlimited? | Sender Keys handles up to ~1,000 efficiently. Beyond that, MLS protocol is needed. |
| 2 | **Can a group be converted from public to private?** | (a) Yes, freely. (b) Yes, but triggers media key migration (public → private prefix in S3). (c) No — type is immutable. | Type changes require S3 key migration; add to `group_type_changed` event handler. |
| 3 | **Group handles — can they be changed?** | (a) Immutable once set. (b) Changeable by owner, with redirect from old handle. | Old handles should be reserved for 90 days to prevent squatting. |
| 4 | **Multiple owners?** | (a) Exactly one owner (current design). (b) Up to N co-owners. | Single owner keeps role hierarchy clean. Co-owner requests can be addressed by making both users Admins and the primary owner the formal owner. |
| 5 | **What happens to a group when the owner deletes their account?** | (a) Group is deleted. (b) Ownership transfers to the oldest Admin. (c) Group enters a 30-day grace period. | Recommend (b) with a fallback to (c) if no Admins exist. |
| 6 | **Upload policy — who can change it?** | Owner only or Admin+? | Recommend Admin+ for flexibility, since Admins already control group settings. |
| 7 | **Storage quota enforcement timing?** | (a) Check quota before issuing presigned URL (prevents upload). (b) Check after upload (easier, but allows brief overages). | Recommend (a) — fail fast is a better UX than post-upload rejection. |
| 8 | **Group search — full text or prefix?** | PostgreSQL `ILIKE` for v1, Milvus vector search for relevance ranking later? | `ILIKE` on `handle` + `display_name` is fine for v1. |
| 9 | **Invite link default expiry?** | 7 days, 30 days, never? | Default 7 days; allow admin to set custom expiry up to 1 year. |
| 10 | **Audit log retention?** | 90 days, 1 year, forever? | 90 days covers most moderation needs without unbounded storage growth. |
