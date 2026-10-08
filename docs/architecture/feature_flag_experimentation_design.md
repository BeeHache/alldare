# Native Feature Flag & Experimentation Engine — Architecture & Implementation Design

> **Target Topology:** Droplet B Control Plane (`alldare-admin`) + Droplet A Runtime Evaluation (`alldare-api` & Valkey 8.0)  
> **Classification:** Operations, Platform Reliability, Release Engineering, and Growth Telemetry  
> **Security Baseline:** Staff Flag Management Air-Gapped via Tailscale (`tailscale0`); Public Client Evaluation via `alldare-api` BFF  
> **Master References:** [`docs/infrastructure/admin_droplet_infrastructure_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/admin_droplet_infrastructure_design.md), [`docs/infrastructure/master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md), & [`AGENTS.md`](file:///home/ben/Projects/alldare/AGENTS.md)

---

## 1. Executive Summary & Design Rationale

Feature toggles and experimentation platforms (such as Unleash or LaunchDarkly) are critical for continuous deployment, canary releases, and data-driven product decisions. However, external SaaS providers and dedicated commercial self-hosted containers present severe operational trade-offs for Alldare:

1. **Elimination of SaaS Subscription Costs ($0 vs. $80+/mo):**
   * Commercial solutions like LaunchDarkly or Unleash Enterprise cost hundreds of dollars monthly, violating Alldare's $80/mo break-even operational budget constraint.
2. **Compute & Memory Overhead Elimination:**
   * Self-hosting Unleash requires a separate Node.js application server, dedicated PostgreSQL schemas, and background sync workers, consuming 1.0–1.5 GB of RAM. A native solution leverages existing PostgreSQL (`alldare_admin` on Droplet B), Valkey 8.0 in-memory caches, and ClickHouse OLAP on Droplet A with near-zero additional RAM footprint.
3. **Zero Network Egress & Sub-Millisecond Evaluation:**
   * Evaluating flags natively inside the Spring Boot BFF (`alldare-api`) against Valkey in-memory caches avoids third-party API latency and network egress bandwidth.
4. **Unified RBAC & Audit Compliance:**
   * Admin operations inherit the air-gapped security perimeter of Droplet B (zero public ingress ports, WireGuard Tailscale mesh) and integrate directly with Alldare's administrative audit logging and role-based access control.

---

## 2. Platform Architecture & Data Flow

```mermaid
flowchart TD
    subgraph DropletB["Droplet B: Admin Control Plane (Tailscale Air-Gapped)"]
        ADMIN_STAFF["Platform Staff / Ops"] -->|Tailscale HTTPS| ADMIN_UI["alldare-admin-ui (Angular 19)"]
        ADMIN_UI -->|REST /api/v1/admin/flags| ADMIN_SVC["alldare-admin (Spring Boot 4.x)"]
        ADMIN_SVC -->|Read / Write| PG_ADMIN[("PostgreSQL: feature_flags")]
        ADMIN_SVC -->|Audit Log| PG_AUDIT[("PostgreSQL: admin_audit_logs")]
        ADMIN_SVC -->|Publish Invalidation| VK_STREAM["Valkey: stream:feature_flags"]
    end

    subgraph DropletA["Droplet A: Core Platform Node (Public Ingress)"]
        VK_CACHE[("Valkey 8.0: flags:active Cache")]
        VK_STREAM -->|VPC Sync Worker| VK_CACHE
        
        GW["OpenResty Gateway"] -->|Reverse Proxy /flags| BFF["alldare-api (BFF Service)"]
        BFF -->|Read Fast Cache| VK_CACHE
        BFF -->|Deterministic Evaluator| EVAL["FeatureFlagEvaluator (alldare-common)"]

        NOTIF["alldare-notifications"] -->|SSE Kill Switch Events| CLIENT_STREAM["Client SSE Stream"]
        VK_STREAM -->|Stream Listener| NOTIF

        CH[("ClickHouse: exposure_events & conversions")]
        STAT_SVC["alldare-statistics"] -->|Batch Insert Ingestion| CH
    end

    subgraph Clients["Client Applications"]
        PUB_UI["alldare-publisher (Creator Studio SPA)"]
        WEB_UI["alldare-web (Social Platform SPA)"]
        MOB_APP["alldare-mobile (KMP Android/iOS)"]
    end

    CLIENTS -->|1. Boot: GET /api/v1/flags| GW
    CLIENTS -->|2. SSE: Live Kill Switch Stream| NOTIF
    CLIENTS -->|3. Exposure Telemetry| STAT_SVC
```

### Component Roles & Responsibilities

| Component | Host / Network | Role & Responsibilities |
| :--- | :--- | :--- |
| **`alldare-admin-ui`** | Droplet B (`tailscale0`) | Staff dashboard for toggling flags, adjusting rollout sliders (0–100%), configuring tier gates, defining A/B test variants, and reviewing real-time funnel conversion metrics. |
| **`alldare-admin`** | Droplet B (`tailscale0`) | Source-of-truth CRUD API for feature flags. Enforces audit logging and publishes invalidation messages to Valkey over the private VPC. |
| **`PostgreSQL`** | Droplet B / Managed DB | Persistent datastore containing `feature_flags` and `admin_audit_logs`. |
| **`Valkey 8.0`** | Droplet A (Port 6380) | In-memory key-value cache holding active flag definitions in `flags:active` hash and streaming invalidations on `stream:feature_flags`. |
| **`alldare-api` (BFF)** | Droplet A (Port 8080) | Pre-evaluates feature flags for incoming requests (`GET /api/v1/flags`). Evaluates user ID, subscription tier, and device identifier before returning pre-computed boolean/variant states to the client. |
| **`alldare-notifications`**| Droplet A (Port 8088) | Dispatches real-time Server-Sent Events (SSE) to connected clients when critical flags or kill switches are modified. |
| **`ClickHouse`** | Droplet A (Port 8123) | High-performance columnar OLAP storing `exposure_events` and user interaction funnels to compute statistical significance and conversion rates for A/B tests. |
| **Clients** | Web & Mobile | Cache pre-evaluated flags upon application boot (`provideAppInitializer`), conditionally render UI elements (`@if` / `@switch`), and record exposure telemetry. |

---

## 3. Database Schema & Data Models

All administrative configurations reside in the `alldare_admin` PostgreSQL schema.

```mermaid
erDiagram
    feature_flags {
        uuid id PK
        varchar key
        varchar name
        text description
        boolean enabled
        int rollout_percentage
        jsonb allowed_tiers
        jsonb target_user_ids
        jsonb variants
        timestamp created_at
        timestamp updated_at
        uuid updated_by
    }

    admin_audit_logs {
        uuid id PK
        uuid admin_user_id
        varchar action
        varchar resource_type
        varchar resource_id
        jsonb old_state
        jsonb new_state
        timestamp created_at
    }

    feature_flags ||--o{ admin_audit_logs : "tracked in"
```

### PostgreSQL DDL (`alldare_admin` schema)

```sql
CREATE TABLE IF NOT EXISTS feature_flags (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    key VARCHAR(100) NOT NULL UNIQUE,
    name VARCHAR(255) NOT NULL,
    description TEXT,
    enabled BOOLEAN NOT NULL DEFAULT FALSE,
    rollout_percentage INT NOT NULL DEFAULT 0 CHECK (rollout_percentage >= 0 AND rollout_percentage <= 100),
    allowed_tiers JSONB NOT NULL DEFAULT '[]'::jsonb, -- e.g. ["ALLDARE_PLUS", "CREATOR_PRO"]
    target_user_ids JSONB NOT NULL DEFAULT '[]'::jsonb, -- Whitelisted UUIDs for testing/canary
    variants JSONB NOT NULL DEFAULT '[]'::jsonb, -- e.g. [{"key": "control", "weight": 50}, {"key": "variant_b", "weight": 50}]
    created_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT NOW(),
    updated_by UUID NOT NULL
);

CREATE INDEX idx_feature_flags_key ON feature_flags(key);
CREATE INDEX idx_feature_flags_enabled ON feature_flags(enabled);
```

### ClickHouse Telemetry DDL (`exposure_events`)

```sql
CREATE TABLE IF NOT EXISTS alldare_analytics.exposure_events (
    timestamp DateTime64(3, 'UTC') DEFAULT now64(3),
    flag_key LowCardinality(String),
    variant_key LowCardinality(String),
    user_id UUID,
    device_id String,
    user_tier LowCardinality(String),
    platform LowCardinality(String) -- 'web_publisher', 'web_social', 'mobile_android', 'mobile_ios'
) ENGINE = MergeTree()
PARTITION BY toYYYYMM(timestamp)
ORDER BY (flag_key, variant_key, timestamp, user_id);
```

---

## 4. Evaluation Engine Specification (`alldare-common`)

Flag evaluation logic is standardized in a stateless evaluator class shared between backend services and the API Gateway.

### Deterministic Hash & Gating Logic

Evaluation occurs strictly in hierarchical priority order:

1. **Master Kill Switch Check:**
   If `flag.enabled == false`, evaluation immediately terminates. Result: `enabled = false`, `variant = null`.
2. **Explicit Target User Allowlist Check:**
   If `user.id != null` and `flag.target_user_ids.contains(user.id)`, evaluation short-circuits. Result: `enabled = true`.
3. **Subscription Tier Gate Check:**
   If `flag.allowed_tiers.isNotEmpty()` and `!flag.allowed_tiers.contains(user.tier)`, evaluation terminates. Result: `enabled = false`. (e.g. Free users cannot access a `CREATOR_PRO` feature regardless of percentage rollouts).
4. **Deterministic Percentage Bucketing:**
   To guarantee sticky flag assignment across user sessions without storing individual state in a database:
   * A hash key is formed: `flag.key + ":" + (user.id != null ? user.id : device.id)`.
   * A Murmur3 32-bit integer hash is computed.
   * Bucket value: `bucket = Math.abs(murmur3(hashKey)) % 100`.
   * If `bucket < flag.rollout_percentage`, `enabled = true`; otherwise `false`.
5. **Variant Distribution (A/B Testing):**
   If `enabled == true` and `flag.variants` are defined:
   * Calculate cumulative weight sum (e.g. 100%).
   * Variant bucket value: `variantBucket = Math.abs(murmur3(flag.key + ":variant:" + identifier)) % totalWeight`.
   * Select the variant corresponding to the partitioned weight range.

```java
package online.alldare.common.featureflag;

import com.google.common.hash.Hashing;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.UUID;

public class FeatureFlagEvaluator {

    public static EvaluationResult evaluate(
            FeatureFlagDto flag, 
            UUID userId, 
            String deviceId, 
            String userTier) {
        
        // 1. Kill Switch
        if (!flag.isEnabled()) {
            return EvaluationResult.disabled(flag.getKey());
        }

        // 2. Allowlist override
        if (userId != null && flag.getTargetUserIds().contains(userId.toString())) {
            return resolveVariant(flag, userId.toString());
        }

        // 3. Subscription Tier gate
        if (flag.getAllowedTiers() != null && !flag.getAllowedTiers().isEmpty()) {
            if (userTier == null || !flag.getAllowedTiers().contains(userTier)) {
                return EvaluationResult.disabled(flag.getKey());
            }
        }

        // 4. Percentage Rollout
        if (flag.getRolloutPercentage() <= 0) {
            return EvaluationResult.disabled(flag.getKey());
        }

        String identifier = userId != null ? userId.toString() : deviceId;
        if (identifier == null || identifier.isBlank()) {
            identifier = UUID.randomUUID().toString();
        }

        int hash = Math.abs(Hashing.murmur3_32_fixed()
                .hashString(flag.getKey() + ":" + identifier, StandardCharsets.UTF_8)
                .asInt());
        int bucket = hash % 100;

        if (bucket >= flag.getRolloutPercentage()) {
            return EvaluationResult.disabled(flag.getKey());
        }

        // 5. Variant selection
        return resolveVariant(flag, identifier);
    }

    private static EvaluationResult resolveVariant(FeatureFlagDto flag, String identifier) {
        List<VariantDto> variants = flag.getVariants();
        if (variants == null || variants.isEmpty()) {
            return EvaluationResult.enabled(flag.getKey(), null);
        }

        int totalWeight = variants.stream().mapToInt(VariantDto::getWeight).sum();
        if (totalWeight <= 0) {
            return EvaluationResult.enabled(flag.getKey(), variants.get(0).getKey());
        }

        int hash = Math.abs(Hashing.murmur3_32_fixed()
                .hashString(flag.getKey() + ":variant:" + identifier, StandardCharsets.UTF_8)
                .asInt());
        int weightBucket = hash % totalWeight;

        int currentWeight = 0;
        for (VariantDto variant : variants) {
            currentWeight += variant.getWeight();
            if (weightBucket < currentWeight) {
                return EvaluationResult.enabled(flag.getKey(), variant.getKey());
            }
        }

        return EvaluationResult.enabled(flag.getKey(), variants.get(0).getKey());
    }
}
```

---

## 5. Control Plane REST API & Admin UI (`alldare-admin`)

### Staff REST API (Isolated on Droplet B)

All endpoints require administrative bearer token authentication (`ROLE_PLATFORM_ADMIN`).

```http
### List All Feature Flags
GET /api/v1/admin/flags
Accept: application/json

### Create New Feature Flag
POST /api/v1/admin/flags
Content-Type: application/json

{
  "key": "podcast-strategy-b-chunked-stream",
  "name": "Strategy B Chunked MP3 Streaming Proxy",
  "description": "Proxies podcast MP3 audio streams through alldare-podcasts chunked buffer engine",
  "enabled": false,
  "rolloutPercentage": 25,
  "allowedTiers": ["CREATOR_PRO", "ALLDARE_PLUS"],
  "targetUserIds": [],
  "variants": [
    {"key": "control", "weight": 50},
    {"key": "aggressive_preload", "weight": 50}
  ]
}

### Update Feature Flag Configuration
PUT /api/v1/admin/flags/{id}
Content-Type: application/json

### Emergency Kill Switch Toggle (Instant Valkey Cache Eviction & SSE Invalidation)
PATCH /api/v1/admin/flags/{id}/toggle
Content-Type: application/json

{
  "enabled": false,
  "reason": "Production incident INC-2026-10: Memory pressure on chunked audio transcoders"
}
```

### Staff Admin Web UI (`alldare-admin-ui`)

The Staff Admin SPA provides an operational interface:
* **One-Click Master Toggle:** Instantly disables a flag platform-wide within <50ms.
* **Percentage Rollout Slider:** Interactive slider (0% to 100%) for canary releases.
* **Tier Gating Selector:** Checkbox chips for `FREE`, `ALLDARE_PLUS`, and `CREATOR_PRO`.
* **Variant Configuration Table:** Assign key names and traffic weights for A/B split testing.
* **A/B Conversion Funnel Visualizer:** Real-time graphs querying ClickHouse for exposure count, conversion count, conversion rate, and statistical significance p-value.

---

## 6. Frontend & Client Integration Pattern

### 1. BFF Endpoint (`alldare-api`)

Public web and mobile clients do not receive raw business rules (such as tier restriction algorithms or internal targeting UUID lists). Instead, the Gateway BFF pre-evaluates all flags for the calling context and returns a lightweight dictionary:

```http
GET /api/v1/flags
Authorization: Bearer <JWT_TOKEN>
X-Device-Id: 9f82d5a1-7c42-491a-b9c1-58137f2a1b9c
```

**Response (`200 OK`):**
```json
{
  "flags": {
    "podcast-strategy-b-chunked-stream": {
      "enabled": true,
      "variant": "aggressive_preload"
    },
    "studio-4k-transcoding-ui": {
      "enabled": true,
      "variant": null
    },
    "merch-tab-integration": {
      "enabled": false,
      "variant": null
    }
  }
}
```

### 2. Angular Bootstrap & Service (`alldare-publisher` & `alldare-web`)

To prevent layout shifts, flickering, and flash of un-styled content (FOUC), flags are loaded during application initialization using `provideAppInitializer`:

```typescript
// src/app/core/services/feature-flag.service.ts
import { Injectable, signal, computed } from '@angular/core';
import { HttpClient } from '@angular/common/http';
import { firstValueFrom } from 'rxjs';

export interface FlagState {
  enabled: boolean;
  variant: string | null;
}

@Injectable({ providedIn: 'root' })
export class FeatureFlagService {
  private readonly flagsState = signal<Record<string, FlagState>>({});

  constructor(private readonly http: HttpClient) {}

  public async initialize(): Promise<void> {
    try {
      const response = await firstValueFrom(
        this.http.get<{ flags: Record<string, FlagState> }>('/api/v1/flags')
      );
      this.flagsState.set(response.flags);
    } catch (error) {
      console.warn('Feature flags failed to load during boot, defaulting to disabled', error);
      this.flagsState.set({});
    }
  }

  public isEnabled(key: string): boolean {
    return this.flagsState()[key]?.enabled ?? false;
  }

  public getVariant(key: string): string | null {
    return this.flagsState()[key]?.variant ?? null;
  }

  public updateFlag(key: string, enabled: boolean, variant: string | null = null): void {
    this.flagsState.update(current => ({
      ...current,
      [key]: { enabled, variant }
    }));
  }
}
```

```typescript
// src/app/app.config.ts
import { ApplicationConfig, provideAppInitializer, inject } from '@angular/core';
import { FeatureFlagService } from './core/services/feature-flag.service';

export const appConfig: ApplicationConfig = {
  providers: [
    provideAppInitializer(() => {
      const flagService = inject(FeatureFlagService);
      return flagService.initialize();
    })
  ]
};
```

### 3. Declarative Template Usage

```html
<!-- Binary Feature Toggle -->
@if (flagService.isEnabled('studio-4k-transcoding-ui')) {
  <app-video-transcode-quality-selector [supports4k]="true" />
} @else {
  <app-video-transcode-quality-selector [supports4k]="false" />
}

<!-- Multi-Variant A/B Test -->
@switch (flagService.getVariant('onboarding-wizard-style')) {
  @case ('interactive_checklist') {
    <app-onboarding-checklist />
  }
  @case ('video_walkthrough') {
    <app-onboarding-video />
  }
  @default {
    <app-onboarding-classic-modal />
  }
}
```

### 4. Angular Route Guard Protection

```typescript
// src/app/core/guards/feature-flag.guard.ts
import { inject } from '@angular/core';
import { CanActivateFn, Router } from '@angular/router';
import { FeatureFlagService } from '../services/feature-flag.service';

export function featureFlagGuard(flagKey: string, fallbackRedirect: string = '/dashboard'): CanActivateFn {
  return () => {
    const flagService = inject(FeatureFlagService);
    const router = inject(Router);

    if (flagService.isEnabled(flagKey)) {
      return true;
    }

    return router.parseUrl(fallbackRedirect);
  };
}
```

### 5. Real-Time Kill Switch Propagation (SSE)

When a critical bug or performance regression occurs in production, an admin flips the toggle in `alldare-admin-ui`. `alldare-notifications` receives the change event from `stream:feature_flags` and broadcasts it to active client SSE sessions:

```typescript
// SSE event handler in client application
this.sseService.onEvent('FEATURE_FLAG_UPDATED').subscribe((event) => {
  const { key, enabled, variant } = event.payload;
  this.flagService.updateFlag(key, enabled, variant);
  
  if (!enabled && this.isCurrentlyViewingRouteGuardedBy(key)) {
    this.router.navigate(['/dashboard'], { 
      queryParams: { notice: 'Feature temporarily paused for maintenance' } 
    });
  }
});
```

---

## 7. A/B Testing & Funnel Telemetry in ClickHouse

### Telemetry Pipeline

When a user encounters an active experiment variant, the client issues a non-blocking beacon to `alldare-statistics`:

```http
POST /api/v1/telemetry/exposure
Content-Type: application/json

{
  "flagKey": "podcast-publish-cta-style",
  "variantKey": "floating_action_pill",
  "timestamp": "2026-10-08T11:20:00.123Z"
}
```

### ClickHouse Conversion Funnel & p-Value Query

To evaluate which variant wins in an experiment (e.g. comparing published podcasts between `control` and `floating_action_pill`):

```sql
SELECT
    exp.variant_key,
    count(DISTINCT exp.user_id) AS total_exposures,
    count(DISTINCT conv.user_id) AS total_conversions,
    round(total_conversions / total_exposures * 100, 2) AS conversion_rate_percent
FROM alldare_analytics.exposure_events AS exp
LEFT JOIN (
    SELECT DISTINCT user_id
    FROM alldare_analytics.podcast_events
    WHERE event_type = 'podcast_published'
      AND timestamp >= '2026-10-01 00:00:00'
) AS conv ON exp.user_id = conv.user_id
WHERE exp.flag_key = 'podcast-publish-cta-style'
  AND exp.timestamp >= '2026-10-01 00:00:00'
GROUP BY exp.variant_key
ORDER BY conversion_rate_percent DESC;
```

---

## 8. Phased Implementation Roadmap

```mermaid
flowchart LR
    P1["Phase 1: Common Evaluator & DB"] --> P2["Phase 2: Droplet B Staff Admin"]
    P2 --> P3["Phase 3: BFF & Invalidation Sync"]
    P3 --> P4["Phase 4: Frontend SDK & UI Toggles"]
    P4 --> P5["Phase 5: ClickHouse A/B Telemetry"]
```

### Phase 1: Shared Core & Persistence (Week 1)
* Create `feature_flags` table and indexes in `alldare_admin` PostgreSQL database.
* Implement `FeatureFlagDto`, `VariantDto`, and `FeatureFlagEvaluator` in `alldare-common`.
* Add unit test suite with 100% branch coverage verifying kill switches, allowlists, tier gates, and Murmur3 stickiness.

### Phase 2: Droplet B Staff Admin Plane (Week 1–2)
* Implement `FeatureFlagService` and `AdminFeatureFlagController` in `alldare-admin`.
* Implement audit log integration recording every flag change to `admin_audit_logs`.
* Build Angular 19 management interface in `alldare-admin-ui` (table, toggle switches, percentage sliders, tier selectors).

### Phase 3: Gateway Cache & Real-Time Invalidation (Week 2)
* Configure `stream:feature_flags` publish worker in `alldare-admin`.
* Implement Valkey in-memory caching and Redis stream listener on Droplet A.
* Implement `GET /api/v1/flags` endpoint in `alldare-api` BFF.
* Wire invalidation events into `alldare-notifications` SSE router.

### Phase 4: Client Web & Mobile SDK Integration (Week 3)
* Implement `FeatureFlagService` with `provideAppInitializer` in `alldare-publisher` and `alldare-web`.
* Implement `featureFlagGuard` route protection.
* Integrate SSE listener for live zero-refresh kill switches.
* Wire `:shared` Kotlin feature flag repository in `alldare-mobile` (KMP).

### Phase 5: A/B Testing & Conversion Analytics (Week 3–4)
* Create `alldare_analytics.exposure_events` table in ClickHouse.
* Add exposure beacon endpoint in `alldare-statistics`.
* Add statistical funnel reports and conversion charts to `alldare-admin-ui`.
