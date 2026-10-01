# 🔍 Alldare Platform — Fresh Review Report (October 2026)

**Date:** 2026-10-01  
**Scope:** All 25 repositories across backend, frontend, mobile, infrastructure, and documentation  
**Methodology:** 4 parallel reviewer agents scanning every source file  
**Previous Audit:** [Comprehensive Audit Report (2026-10-01)](file:///home/ben/.gemini/antigravity-cli/brain/fb311c10-2d4c-4b73-ab02-9c726c0b40d5/platform_comprehensive_audit_2026_10_01.md)

---

## Executive Summary

| Severity | Count | Primary Impact Areas |
|----------|:-----:|---------------------|
| 🔴 **CRITICAL** | 6 | Security (5), Performance (1) |
| 🟠 **HIGH** | 18 | Security (8), Architecture (5), Testing (3), Performance (1), Configuration (1) |
| 🟡 **MEDIUM** | 18 | Architecture (7), Security (4), Testing (3), Documentation (2), Accessibility (1), Performance (1) |
| 🟢 **LOW** | 19 | Configuration (7), Architecture (4), Testing (3), Documentation (3), Security (1), Performance (1) |
| **Total** | **61** | |

### Cross-Cutting Themes

1. **gRPC Transition Half-Life:** Services migrated from REST → gRPC still carry dead `@RestControllerAdvice`, unused REST DTOs, and `SecurityConfig` HTTP matchers for retired endpoints. Raw exceptions propagate as `Status.UNKNOWN` instead of typed gRPC status codes. `alldare-profiles` is the gold standard; all others should align.

2. **Gateway Secret Fail-Open:** Multiple services (`alldare-api`, `alldare-financial`, `alldare-podcasts`) silently disable authentication when `GATEWAY_INTERNAL_SECRET` is empty, allowing direct unauthenticated access to billing, post creation, and podcast management endpoints.

3. **Token Handling Vulnerabilities:** JWT tokens appear in URL query parameters (`alldare-publisher`, `alldare-phase0-ui`), mobile Logcat (`alldare-mobile`), and are leaked to external origins by interceptors (`alldare-publisher`).

4. **Missing Docker Compose Services:** `alldare-podcasts` and `alldare-financial` have no container definitions in `docker-compose.local.yml` despite being actively referenced by gateway routing and API gRPC clients.

---

## 🔴 CRITICAL Findings (6)

### CR-1 — `dev-` Mock Token Admin Bypass in Gateway Lua
**Service:** `alldare-gateway`  
**Location:** [verify_jwt.lua#L44-L51](file:///home/ben/Projects/alldare/alldare-gateway/lua/verify_jwt.lua#L44-L51)

Any bearer token starting with `dev-` grants full `ROLE_ADMIN` + `CREATOR_PRO` + subscriber privileges when `ngx.var.host` is nil (HTTP/1.0, direct IP connections). External callers can bypass all JWT cryptographic verification.

**Fix:** Gate behind an explicit `ALLOW_DEV_TOKEN_BYPASS=true` env var defaulting to disabled, and require `ngx.var.host` to be present.

---

### CR-2 — Live GitHub OAuth Secret in `.env`
**Service:** `alldare-infrastructure`  
**Location:** [.env#L29-L30](file:///home/ben/Projects/alldare/alldare-infrastructure/.env#L29-L30)

GitHub OAuth Client ID (`Ov23ligBiMLezaNhJZDO`) and Client Secret (`e7bf9b40...`) appear in plaintext. While `.gitignore`d, retaining live secrets on disk risks leakage.

**Fix:** Revoke and rotate the GitHub OAuth secret immediately. Replace with placeholder values.

---

### CR-3 — Sensitive Token Logging to Android Logcat
**Service:** `alldare-mobile`  
**Location:** [AuthRepository.kt#L86-L88, L114, L188-L190](file:///home/ben/Projects/alldare/alldare-mobile/shared/src/commonMain/kotlin/online/alldare/mobile/shared/data/repository/AuthRepository.kt#L86-L88)

Full plaintext access tokens, decoded JWT payloads, and refresh tokens are logged via Kermit `Logger.d`. Any app or `adb` process with log-reading capability can intercept user sessions (CWE-532).

**Fix:** Strip all credential values from log statements. Configure Kermit severity to `Severity.Assert` in release builds.

---

### CR-4 — Publisher Dockerfile Redirects All API Traffic to `alldare.local`
**Service:** `alldare-publisher`  
**Location:** [Dockerfile#L24-L32](file:///home/ben/Projects/alldare/alldare-publisher/Dockerfile#L24-L32)

Embedded Nginx config hardcodes HTTP 302 redirects for `/oauth2/`, `/login/oauth2/code/`, and `/api/` to `https://alldare.local$request_uri`. Any non-local deployment breaks entirely.

**Fix:** Remove hardcoded redirect. Use `proxy_pass` to the gateway or environment-injected upstream.

---

### CR-5 — ClickHouse `findAll().stream()` OOM in Statistics
**Service:** `alldare-statistics`  
**Location:** [StatisticsService.java#L199-L204](file:///home/ben/Projects/alldare/alldare-statistics/src/main/java/online/alldare/statistics/service/StatisticsService.java#L199-L204)

`getRelatedHashtags` loads the entire `hashtag_cooccurrence` table into JVM memory. In production with millions of rows, this causes `OutOfMemoryError`.

**Fix:** Replace `findAll()` with a targeted parameterized query filtering by tag and limiting results server-side.

---

### CR-6 — MinIO Webhook Blocked by Spring Security Mismatch
**Service:** `alldare-media`  
**Location:** [SecurityConfig.java#L20-L28](file:///home/ben/Projects/alldare/alldare-media/src/main/java/online/alldare/media/config/SecurityConfig.java#L20-L28)

`SecurityConfig` permits `/api/v1/storage/webhook`, but the actual webhook handler is at `/internal/api/v1/media/webhooks/upload-notification`. MinIO notifications are rejected with 401 in live deployments.

**Fix:** Update `SecurityConfig` to permit `ApiRoutes.MEDIA_WEBHOOKS_BASE + "/**"`.

---

## 🟠 HIGH Findings (18)

| ID | Finding | Service | Location |
|----|---------|---------|----------|
| **H-1** | `GatewaySecretFilter` fail-open: empty secret disables all auth | `alldare-api` | [GatewaySecretFilter.java#L34-L47](file:///home/ben/Projects/alldare/alldare-api/src/main/java/online/alldare/api/config/GatewaySecretFilter.java#L34-L47) |
| **H-2** | `.anyRequest().permitAll()` + no method security; `X-User-Id` spoofable on posts | `alldare-api` | [SecurityConfig.java#L13-L33](file:///home/ben/Projects/alldare/alldare-api/src/main/java/online/alldare/api/config/SecurityConfig.java#L13-L33) |
| **H-3** | Unauthenticated billing access when gateway secret unset | `alldare-financial` | [SecurityConfig.java#L15-L19](file:///home/ben/Projects/alldare/alldare-financial/src/main/java/online/alldare/financial/config/SecurityConfig.java#L15-L19) |
| **H-4** | Silent fallback to mock sandbox bypasses Stripe webhook verification | `alldare-financial` | [StripeProperties.java#L27-L33](file:///home/ben/Projects/alldare/alldare-financial/src/main/java/online/alldare/financial/config/StripeProperties.java#L27-L33) |
| **H-5** | Public RSS & index HTML routes blocked by `SecurityConfig` (401 for crawlers) | `alldare-podcasts` | [SecurityConfig.java#L24-L35](file:///home/ben/Projects/alldare/alldare-podcasts/src/main/java/online/alldare/podcasts/config/SecurityConfig.java#L24-L35) |
| **H-6** | `X-User-Id` spoofing + fallback to default creator UUID | `alldare-podcasts` | [PodcastFeedController.java#L75-L85](file:///home/ben/Projects/alldare/alldare-podcasts/src/main/java/online/alldare/podcasts/controller/PodcastFeedController.java#L75-L85) |
| **H-7** | Ads gRPC client configured on port `9088` (should be `9085`) | `alldare-podcasts` | [application.yaml#L74-L76](file:///home/ben/Projects/alldare/alldare-podcasts/src/main/resources/application.yaml#L74-L76) |
| **H-8** | Hardcoded fake engagement stats (`likes=5`, `shares=2`) in gRPC | `alldare-statistics` | [StatisticsGrpcService.java#L68-L69](file:///home/ben/Projects/alldare/alldare-statistics/src/main/java/online/alldare/statistics/service/StatisticsGrpcService.java#L68-L69) |
| **H-9** | Auth interceptor skips Bearer token on all absolute URLs (OpenAPI clients use absolute) | `alldare-web` | [auth.interceptor.ts#L11-L20](file:///home/ben/Projects/alldare/alldare-web/src/app/core/interceptors/auth.interceptor.ts#L11-L20) |
| **H-10** | Unsafe client-side JWT parsing assigns admin roles on `/me` failure | `alldare-web` | [auth.service.ts#L104-L126](file:///home/ben/Projects/alldare/alldare-web/src/app/core/services/auth.service.ts#L104-L126) |
| **H-11** | Missing `/post/:id` route — shared post links 404 | `alldare-web` | [app.routes.ts](file:///home/ben/Projects/alldare/alldare-web/src/app/app.routes.ts) |
| **H-12** | JWT interceptor leaks Bearer tokens to external URLs | `alldare-publisher` | [jwt.interceptor.ts#L34-L49](file:///home/ben/Projects/alldare/alldare-publisher/src/app/core/interceptors/jwt.interceptor.ts#L34-L49) |
| **H-13** | JWT token passed via query parameters (OWASP ASVS 3.1.1) | `alldare-publisher` | [auth.service.ts#L48-L71](file:///home/ben/Projects/alldare/alldare-publisher/src/app/core/services/auth.service.ts#L48-L71) |
| **H-14** | Dev self-signed cert bundled as trust anchor for production domain | `alldare-mobile` | [network_security_config.xml#L3-L10](file:///home/ben/Projects/alldare/alldare-mobile/androidApp/src/main/res/xml/network_security_config.xml#L3-L10) |
| **H-15** | R8/ProGuard disabled in release builds | `alldare-mobile` | [build.gradle.kts#L20-L26](file:///home/ben/Projects/alldare/alldare-mobile/androidApp/build.gradle.kts#L20-L26) |
| **H-16** | Missing `FINANCIAL_SERVICE_URL` env directive in `nginx.conf` | `alldare-gateway` | [nginx.conf#L3-L18](file:///home/ben/Projects/alldare/alldare-gateway/nginx.conf#L3-L18) |
| **H-17** | Web upstream hostname mismatches in gateway defaults | `alldare-gateway` | [gateway.conf#L130, L639](file:///home/ben/Projects/alldare/alldare-gateway/conf.d/gateway.conf#L130) |
| **H-18** | Missing `podcasts` and `financial` service definitions in Docker Compose | `alldare-infrastructure` | [docker-compose.local.yml](file:///home/ben/Projects/alldare/alldare-infrastructure/docker/docker-compose.local.yml) |

---

## 🟡 MEDIUM Findings (18)

| ID | Finding | Service |
|----|---------|---------|
| M-1 | Raw gRPC exception propagation → `Status.UNKNOWN` | `alldare-auth`, `alldare-posts`, `alldare-feeds`, `alldare-comments` |
| M-2 | Dead `@RestControllerAdvice` in gRPC-only services | `alldare-feeds`, `alldare-comments`, `alldare-profiles`, `alldare-statistics` |
| M-3 | Missing `@Valid` on `MediaDistributionRequestDto` | `alldare-media` |
| M-4 | `AuthGrpcService.loginLocal` policy differs from REST controller | `alldare-auth` |
| M-5 | Duplicate registration throws `RuntimeException` (500) instead of 409 | `alldare-auth` |
| M-6 | `alldare-feeds` port `8082` collides with `cdn-sim` in Docker Compose | `alldare-feeds` |
| M-7 | Unimplemented `getTrendingFeed`/`getUserFeed` returns empty responses | `alldare-feeds` |
| M-8 | Plaintext APNs/FCM device tokens logged | `alldare-notifications` |
| M-9 | Documentation stream key mismatch (`stream:subscriptions:changed` vs `stream:financial`) | `alldare-financial` |
| M-10 | Missing Testcontainers DB integration tests | `alldare-financial` |
| M-11 | Token refresh race condition in auth interceptor | `alldare-web` |
| M-12 | 30+ hardcoded English strings in media/studio components | `alldare-web` |
| M-13 | Missing test specs for `HomeComponent`, `MediaManagement`, `adminGuard` | `alldare-web` |
| M-14 | Accessibility gaps: missing labels, ARIA states, radio semantics | `alldare-web` |
| M-15 | Missing gRPC client deadlines — thread pool exhaustion risk | `alldare-api` |
| M-16 | Inconsistent error response payloads across API controllers | `alldare-api` |
| M-17 | Broken Mermaid `DFD` node references in infrastructure docs | `docs/` |
| M-18 | Notification port `8087` shown instead of `8088` in `deployment_design.md` | `docs/` |

---

## 🟢 LOW Findings (19)

| ID | Finding | Service |
|----|---------|---------|
| L-1 | `User`/`Admin`/`Mod` don't extend `BaseEntity`; `Admin`/`Mod` are dead code | `alldare-auth` |
| L-2 | Ineffective OAuth2 user service tests (test their own mock) | `alldare-auth` |
| L-3 | Inconsistent cookie flags during logout (missing `HttpOnly`/`Secure`) | `alldare-auth` |
| L-4 | Dead code: `MessageConsumer`, `RedisMessageConsumer`, `SecretsConfig` | `alldare-posts` |
| L-5 | Dead REST DTOs: `CreateCommentRequest`, `UpdateCommentRequest`, `CommentResponse` | `alldare-comments` |
| L-6 | Hardcoded consumer group literal in `LikeEventListener` | `alldare-comments` |
| L-7 | 3 deprecated dead-code stream listeners still as active `@Component` beans | `alldare-media` |
| L-8 | Hardcoded Redis key prefix and snippet constants in notifications | `alldare-notifications` |
| L-9 | SSE endpoint accepts JWT via URL query parameter | `alldare-notifications` |
| L-10 | Server ports lack `${SERVER_PORT:...}` env var fallbacks | Multiple services |
| L-11 | `SecurityConfig` route matchers for retired REST endpoints | `alldare-posts`, `alldare-feeds`, `alldare-profiles` |
| L-12 | Hardcoded API routes in test classes | `alldare-auth` |
| L-13 | Malformed YAML hierarchy in `application-test.yaml` | `alldare-posts` |
| L-14 | `README.md` references PostgreSQL/REST but service uses ClickHouse/gRPC | `alldare-statistics` |
| L-15 | `README.md` references REST clients but service uses gRPC | `alldare-notifications` |
| L-16 | Duplicate/conflicting CORS headers on CDN routes | `alldare-gateway` |
| L-17 | Rate limit key always falls back to `$binary_remote_addr` | `alldare-gateway` |
| L-18 | Production `nginx.conf` uses `.com` instead of `.online` domain | `alldare-infrastructure` |
| L-19 | Design system build excludes `alldare-publisher` and `alldare-phase0-ui` | `alldare-design-system` |

---

## Prioritized Remediation Roadmap

### 🚨 Immediate (Pre-Launch Blockers)

| # | Action | Effort | Findings |
|:-:|--------|:------:|----------|
| 1 | **Gate `dev-` token bypass** behind env var; require `Host` header | 1h | CR-1 |
| 2 | **Rotate GitHub OAuth secret** and replace with placeholder in `.env` | 30m | CR-2 |
| 3 | **Strip credential logging** from `AuthRepository.kt` in mobile | 30m | CR-3 |
| 4 | **Fix Publisher Dockerfile** redirect to use proxy_pass | 1h | CR-4 |
| 5 | **Replace `findAll()` with parameterized query** in statistics | 1h | CR-5 |
| 6 | **Fix media webhook SecurityConfig** path mismatch | 15m | CR-6 |
| 7 | **Require non-empty `GATEWAY_INTERNAL_SECRET`** in production | 2h | H-1, H-2, H-3 |
| 8 | **Fail-fast on missing Stripe keys** in production profile | 1h | H-4 |
| 9 | **Fix podcast SecurityConfig** to permit public RSS/HTML routes | 30m | H-5 |

### ⚡ Short-Term (Next Sprint)

| # | Action | Effort | Findings |
|:-:|--------|:------:|----------|
| 10 | **Fix auth interceptor** URL whitelisting in `alldare-web` | 1h | H-9 |
| 11 | **Remove client-side JWT admin role assignment** fallback | 1h | H-10 |
| 12 | **Add `/post/:id` route** to `alldare-web` | 1h | H-11 |
| 13 | **Fix publisher JWT interceptor** origin whitelist | 1h | H-12, H-13 |
| 14 | **Separate dev cert** from production domain in mobile | 30m | H-14 |
| 15 | **Enable R8 minification** for release builds | 1h | H-15 |
| 16 | **Add `FINANCIAL_SERVICE_URL` env** to gateway `nginx.conf` | 15m | H-16 |
| 17 | **Fix gateway web upstream** hostname defaults | 15m | H-17 |
| 18 | **Add `podcasts` + `financial`** to Docker Compose | 1h | H-18 |
| 19 | **Map gRPC exceptions** to typed status codes (align to profiles pattern) | 3h | M-1 |
| 20 | **Clean dead `@RestControllerAdvice`** from gRPC-only services | 1h | M-2 |
| 21 | **Add gRPC client deadlines** (`5000ms` default) | 1h | M-15 |

### 📋 Medium-Term (Next Month)

| # | Action | Effort | Findings |
|:-:|--------|:------:|----------|
| 22 | Delete dead code (DTOs, listeners, configs) across services | 2h | L-4, L-5, L-7 |
| 23 | Prune retired REST `SecurityConfig` matchers | 1h | L-11 |
| 24 | Add `${SERVER_PORT:...}` env var fallbacks to all services | 30m | L-10 |
| 25 | Implement auth interceptor refresh mutex | 2h | M-11 |
| 26 | Externalize hardcoded strings to i18n in web app | 4h | M-12 |
| 27 | Add missing frontend test specs | 4h | M-13 |
| 28 | Add ARIA attributes and semantic HTML | 4h | M-14 |
| 29 | Fix documentation (ports, stream keys, Mermaid nodes) | 2h | M-9, M-17, M-18, L-14, L-15 |
| 30 | Scope mobile ViewModels to navigation destinations | 3h | Architecture |
| 31 | Integrate design system tokens into publisher/phase0 | 2h | L-19 |

---

## Positive Findings (Unchanged from Previous Audit)

| ✅ | Finding |
|----|---------|
| I1 | `StreamKeys` constants used consistently — zero hardcoded `"stream:..."` strings |
| I2 | `OutboxWorker` pattern adopted uniformly across all 9 stateful services |
| I3 | Flyway migrations sequentially numbered with no gaps |
| I4 | gRPC contracts centralized in `alldare-common/src/main/proto/` |
| I5 | Domain terminology correct ("posts" not "dares", "Media Library" not "Media Vault") |
| I6 | `@MockitoBean` used correctly (39 usages, 0 deprecated `@MockBean`) |
| I7 | Security headers properly configured at gateway (HSTS, X-Frame-Options, CSP) |
| I8 | Stripe webhook signature verification via `Webhook.constructEvent()` |
| I9 | Rate limiting at gateway with zone-based limits |
| I10 | API route centralization excellent in both backend and all Angular apps |
| I11 | Testcontainers broadly adopted for PostgreSQL integration tests |
| I12 | Design system tokens consumed by web (CSS variables) and mobile (Material 3) |
| I13 | `alldare-profiles` gRPC service is the gold standard for typed status mapping |
