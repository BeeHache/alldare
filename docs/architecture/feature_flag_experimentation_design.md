# Unleash Feature Flag & Experimentation Engine — Architecture & Implementation Design

> **Target Topology:** Droplet B Control Plane (`unleash-server`) + Droplet A Runtime Evaluation (`alldare-api` & Unleash Java SDK)  
> **Classification:** Operations, Platform Reliability, Release Engineering, and Growth Telemetry  
> **Security Baseline:** Staff Flag Management Air-Gapped via Tailscale (`tailscale0`); Public Client Evaluation via `alldare-api` BFF  
> **Master References:** [`docs/infrastructure/admin_droplet_infrastructure_design.md`](file:///home/ben/Projects/alldare/docs/infrastructure/admin_droplet_infrastructure_design.md), [`docs/infrastructure/master_infrastructure_plan.md`](file:///home/ben/Projects/alldare/docs/infrastructure/master_infrastructure_plan.md), & [`AGENTS.md`](file:///home/ben/Projects/alldare/AGENTS.md)

---

## 1. Executive Summary & Design Rationale

Feature toggles and experimentation platforms are critical for continuous trunk-based deployment, canary releases, and subscription tier gating. Alldare deploys a self-hosted **Unleash** instance within its air-gapped administration node:

1. **Air-Gapped Control Plane on Droplet B:**
   * Unleash Server (`unleashorg/unleash-server:6.2`) runs exclusively on Droplet B on internal port 4242, backed by the dedicated `unleash` PostgreSQL database. Access is strictly air-gapped behind Tailscale WireGuard (`tailscale0`).
2. **Sub-Microsecond In-Memory Evaluation:**
   * Downstream microservices and the BFF (`alldare-api`) utilize `io.getunleash:unleash-client-java` to poll toggle definitions over the DigitalOcean Private VPC every 15 seconds. Evaluations run locally in-memory with sub-microsecond latency.
3. **Zero Client Token Exposure:**
   * Public web and mobile clients do not interact with Unleash or receive API tokens. Instead, the BFF (`alldare-api`) pre-evaluates toggles based on caller identity (`userId`), tier (`X-User-Tier`), and device (`X-Device-Id`) via `GET /api/v1/flags`.
4. **Subscription Tier Activation Strategy:**
   * A custom Unleash strategy (`subscriptionTier` via `SubscriptionTierStrategy`) natively supports gating features across platform tiers: `FREE`, `ALLDARE_PLUS`, `CREATOR_GROWTH`, and `CREATOR_PRO`.

---

## 2. Platform Architecture & Data Flow

```mermaid
flowchart TD
    subgraph DropletB["Droplet B: Admin Operations Node (Tailscale Air-Gapped)"]
        ADMIN_STAFF["Platform Staff / Ops"] -->|Tailscale HTTPS :4242| UNLEASH_DASH["Unleash Web UI (Staff Console)"]
        UNLEASH_DASH --> UNLEASH_SRV["Unleash Server (Port 4242)"]
        UNLEASH_SRV -->|Read / Write| PG_UNLEASH[("PostgreSQL: unleash DB")]
    end

    subgraph DropletA["Droplet A: Core Platform Node (Public Ingress)"]
        UNLEASH_SRV -->|Private VPC Polling :4242 (15s)| EVAL["FeatureFlagEvaluator (alldare-common)"]
        
        GW["OpenResty Gateway"] -->|Reverse Proxy /api/v1/flags| BFF["alldare-api (BFF Service)"]
        BFF -->|In-Memory Evaluation| EVAL
        
        NOTIF["alldare-notifications"] -->|SSE Kill Switch Events| CLIENT_STREAM["Client SSE Stream"]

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
| **`Unleash Web UI`** | Droplet B (`tailscale0`:4242) | Staff administrative console for creating toggles, defining activation strategies, setting rollout percentages, and managing API tokens. |
| **`Unleash Server`** | Droplet B (Port 4242) | Open-source feature flag engine (`unleashorg/unleash-server:6.2`) serving toggle definitions over the Private VPC. |
| **`PostgreSQL: unleash`**| Droplet B / Managed DB | Dedicated PostgreSQL database persisting toggle configurations, strategies, and audit logs. |
| **`alldare-api` (BFF)** | Droplet A (Port 8080) | Evaluates feature flags for caller context via `GET /api/v1/flags` and maps results into `FeatureFlagsResponseDto`. |
| **`alldare-common`** | Shared Library | Houses `SubscriptionTierStrategy`, `UnleashAutoConfiguration`, `FeatureFlagEvaluator`, and DTO contracts. |
| **`alldare-notifications`**| Droplet A (Port 8088) | Dispatches real-time Server-Sent Events (SSE) to connected clients when kill switches are triggered. |
| **`ClickHouse`** | Droplet A (Port 8123) | Columnar OLAP storing exposure and conversion telemetry. |
| **Clients** | Web & Mobile | Fetch pre-evaluated flags upon application boot (`GET /api/v1/flags`) and conditionally render UI features. |

---

## 3. Unleash Infrastructure & Compose Configuration

The Unleash Server container is provisioned on Droplet B with zero exposure to public ingress:

```yaml
  unleash:
    image: unleashorg/unleash-server:6.2
    container_name: alldare-unleash
    restart: always
    environment:
      DATABASE_URL: "postgres://${ADMIN_DB_USER}:${ADMIN_DB_PASSWORD}@postgres:5432/unleash?sslmode=disable"
      DATABASE_SSL: "false"
      LOG_LEVEL: "warn"
      UNLEASH_URL: "https://admin.alldare.internal/flags"
      BASE_URI_PATH: "/flags"
      AUTH_TYPE: "none"
      INIT_FRONTEND_API_TOKENS: "default:development.unleash-insecure-frontend-api-token"
      INIT_CLIENT_API_TOKENS: "default:development.unleash-insecure-api-token"
    ports:
      - "4242:4242"
    depends_on:
      postgres:
        condition: service_healthy
    networks:
      - internal-admin-net
```

> [!NOTE]
> **Zero-Trust Reverse Proxy SSO & RBAC (`AUTH_TYPE=none`):**
> Unleash trusts the outer OpenResty edge gateway (`alldare-admin-gateway`), which enforces Tailscale WireGuard identity verification and strict `ROLE_ADMIN` role-based access control at `/flags/`. Non-admins or unauthenticated callers are rejected at the edge with `403 Forbidden`, eliminating the need for a secondary password prompt inside Unleash.

Database initialization (`CREATE DATABASE unleash;`) executes during container startup from `postgres-init.sql`.

---

## 4. Evaluation Engine Specification (`alldare-common`)

Flag evaluation logic is standardized via the Unleash Java SDK (`io.getunleash:unleash-client-java:10.1.0`) wrapped in `FeatureFlagEvaluator`.

### Custom Activation Strategy: `SubscriptionTierStrategy`

```java
package online.alldare.common.featureflag.strategy;

import io.getunleash.UnleashContext;
import io.getunleash.strategy.Strategy;
import java.util.Arrays;
import java.util.Map;
import java.util.Set;
import java.util.stream.Collectors;

public class SubscriptionTierStrategy implements Strategy {

  public static final String STRATEGY_NAME = "subscriptionTier";
  public static final String PARAM_TIERS = "subscriptionTier";
  public static final String PARAM_TIERS_FALLBACK = "tier";

  @Override
  public String getName() {
    return STRATEGY_NAME;
  }

  @Override
  public boolean isEnabled(Map<String, String> parameters, UnleashContext unleashContext) {
    if (parameters == null || parameters.isEmpty() || unleashContext == null) {
      return false;
    }

    String configuredTiers = parameters.get(PARAM_TIERS);
    if (configuredTiers == null || configuredTiers.isBlank()) {
      configuredTiers = parameters.get(PARAM_TIERS_FALLBACK);
    }
    if (configuredTiers == null || configuredTiers.isBlank()) {
      return false;
    }

    Set<String> allowedTiers = Arrays.stream(configuredTiers.split(","))
        .map(String::trim)
        .filter(s -> !s.isEmpty())
        .map(s -> s.toUpperCase().replace('-', '_'))
        .collect(Collectors.toSet());

    Map<String, String> properties = unleashContext.getProperties();
    if (properties == null || properties.isEmpty()) {
      return false;
    }

    String contextTier = properties.get(PARAM_TIERS);
    if (contextTier == null || contextTier.isBlank()) {
      contextTier = properties.get(PARAM_TIERS_FALLBACK);
    }
    if (contextTier == null || contextTier.isBlank()) {
      return false;
    }

    String normalizedContextTier = contextTier.trim().toUpperCase().replace('-', '_');
    return allowedTiers.contains(normalizedContextTier);
  }
}
```

### Auto-Configuration & Fallback Handling

`UnleashAutoConfiguration` registers a live `DefaultUnleash` client when `alldare.unleash.enabled=true`. In local test environments where Unleash is absent or disabled, it registers `FakeUnleash`, guaranteeing zero test flakiness or offline failures:

```yaml
alldare:
  unleash:
    enabled: ${UNLEASH_ENABLED:false}
    api-url: ${UNLEASH_API_URL:http://alldare-unleash:4242/api/}
    api-token: ${UNLEASH_API_TOKEN:}
    app-name: ${UNLEASH_APP_NAME:alldare-api}
    instance-id: ${UNLEASH_INSTANCE_ID:default}
    environment: ${SPRING_PROFILES_ACTIVE:development}
```

---

## 5. API Gateway BFF Endpoint (`alldare-api`)

Public web and mobile clients retrieve their evaluated flags upon startup:

* **Endpoint:** `GET /api/v1/flags`
* **Access Policy:** `permitAll()` (evaluates anonymously or with caller context)
* **Context Ingestion:**
  * User UUID parsed from Spring Security `Authentication.getName()`
  * Subscription tier extracted from `X-User-Tier` header
  * Device identifier extracted from `X-Device-Id` header
* **Response Payload:**

```json
{
  "flags": {
    "creator-ai-studio": {
      "name": "creator-ai-studio",
      "enabled": true,
      "variant": "model-v2",
      "payload": "{\"temperature\": 0.7}"
    },
    "dark-mode": {
      "name": "dark-mode",
      "enabled": true
    }
  }
}
```

---

## 6. Client Integration (Angular & Kotlin Multiplatform)

### Angular SPA Bootstrapping (`alldare-publisher` & `alldare-web`)

```typescript
export const appConfig: ApplicationConfig = {
  providers: [
    provideHttpClient(withInterceptors([authInterceptor])),
    provideAppInitializer(() => {
      const featureFlagService = inject(FeatureFlagService);
      return featureFlagService.loadFlags();
    })
  ]
};
```

### Template Gating

```html
@if (flags.isEnabled('creator-ai-studio')) {
  <app-creator-ai-studio />
} @else {
  <app-upgrade-tier-prompt [requiredTier]="'CREATOR_PRO'" />
}
```

---

## 7. Security, Air-Gap Boundaries & Guardrails

1. **Zero External SaaS Egress:**
   * All toggle state and polling occur inside the private VPC. No third-party servers receive IP addresses, user counts, or device IDs.
2. **Administrative Isolation:**
   * Port 4242 is strictly bound to internal Docker networks and Tailscale WireGuard. It is never exposed through OpenResty ingress or public firewall rules.
3. **Graceful Offline Degeneracy:**
   * If the Unleash Server is temporarily unreachable, `DefaultUnleash` evaluates from its local in-memory cache and backup snapshot (`/tmp/unleash-*-repo.json`).
4. **Trunk-Based Development Dark Launches:**
   * All in-progress features merge to `master` dark behind flags evaluated via `FeatureFlagEvaluator.isEnabled(...)`.
