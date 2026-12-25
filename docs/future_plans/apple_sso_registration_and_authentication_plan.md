# Implementation Plan: Apple SSO Registration and Authentication

**Date:** November 2, 2026  
**Status:** Tabled for Future Phase  
**Target Repositories:** `harborline-common`, `harborline-auth`, `harborline-infrastructure`, `harborline` (parent), `harborline-publisher`, `harborline-web`

---

## 1. Goal Description

Implement **Sign in with Apple (Apple SSO)** across the Harborline Platform to enable creators and users to seamlessly register and authenticate using their Apple ID.

This implementation satisfies two critical goals:
1. **Web Creator Onboarding (`harborline-publisher` & `harborline-web`):** Standard OAuth2 / OpenID Connect (OIDC) authorization code flow redirecting creators via Apple's secure login sheet and issuing Harborline session JWTs.
2. **Mobile App Store Compliance (`harborline-mobile`):** In accordance with Apple App Store Review Guideline 4.8, native iOS applications that offer third-party social logins (e.g. Google) must also provide "Sign in with Apple" natively. We introduce a dedicated REST endpoint for native iOS `ASAuthorizationAppleIDCredential` identity token exchange.

---

## 2. User Review Required

> [!IMPORTANT]
> **Apple Developer Credentials & Client Secret Generation:**
> Unlike Google and GitHub, Apple does not provide a static client secret password. Instead, Apple requires an **ES256-signed JWT** (using a private `.p8` key, Team ID, and Key ID) valid for up to 6 months.
> - We implement an automated `AppleClientSecretService` in `harborline-auth` that generates and caches this client secret JWT dynamically when Apple Developer keys are mounted.
> - For environments where a pre-generated secret is preferred, `harborline-auth` will also accept a direct `APPLE_CLIENT_SECRET` environment variable as a fallback.
> - In `test` and local profiles, mock Apple JWKS and key stubs will be used to ensure test suites and offline development run with zero external network dependencies.

> [!NOTE]
> **Apple First-Time Name Capture:**
> Apple provides the user's name (`{"name": {"firstName": "...", "lastName": "..."}}`) **only on the very first authorization request**. Subsequent logins only return the unique pairwise `sub` identifier and (optionally) the private relay email.
> The implementation extracts and persists the name on first registration, associating it with the provisioned profile in `harborline-profiles`.

---

## 3. Architecture & Authentication Flows

```mermaid
sequenceDiagram
    autonumber
    actor Creator as Creator / User
    participant Web as Harborline Publisher / Web
    participant Gateway as Edge Gateway (:80/:443)
    participant Auth as harborline-auth (:9000)
    participant Apple as Apple ID (appleid.apple.com)
    participant DB as Postgres (harborline_auth)
    participant Profiles as harborline-profiles (:9083)

    alt Web OIDC Authorization Code Flow
        Creator->>Web: Click "Sign in with Apple"
        Web->>Gateway: GET /oauth2/authorization/apple
        Gateway->>Auth: Forward to OAuth2 Client
        Auth->>Apple: Redirect to https://appleid.apple.com/auth/authorize
        Creator->>Apple: Authenticate (Face ID / Apple ID)
        Apple->>Auth: POST /login/oauth2/code/apple (code, id_token, user info)
        Auth->>Apple: Exchange code with client_secret JWT at /auth/token
        Auth->>DB: Lookup or provision account & identity (AuthProvider.APPLE)
        Auth->>Profiles: Publish AccountCreatedEvent (Proto)
        Auth->>Web: Set HttpOnly auth_token & redirect to studio/dashboard
    else Native Mobile Identity Token Flow (iOS)
        Creator->>Web: Native Apple Sheet (ASAuthorizationController)
        Apple-->>Creator: Returns identityToken (signed JWT) & authorizationCode
        Creator->>Gateway: POST /api/v1/auth/apple { identityToken, authorizationCode, ... }
        Gateway->>Auth: Forward to AppleAuthController
        Auth->>Apple: Verify identityToken via Apple JWKS (https://appleid.apple.com/auth/keys)
        Auth->>DB: Lookup or provision account & identity (AuthProvider.APPLE)
        Auth->>Creator: Returns LoginResponse { accessToken, ... }
    end
```

---

## 4. Proposed Changes

### Component 1: `harborline-common` (Contract & Shared Enums)

#### [MODIFY] `social.harborline.common.enums.AuthProvider`
- Add `APPLE` enum value with deserialization support.

```diff
 public enum AuthProvider {
   LOCAL,
   GITHUB,
   GOOGLE,
+  APPLE,
   PHONE;
```

#### [MODIFY] `social.harborline.common.constants.ApiRoutes`
- Add routing constants for Apple authorization and native token exchange.

```java
public static final String OAUTH2_AUTH_APPLE = "/oauth2/authorization/apple";
public static final String AUTH_APPLE = "/apple";
```

---

### Component 2: `harborline-auth` (Backend Authentication Service)

#### [NEW] `V3__Add_Apple_Identity_Provider.sql`
- Seed Apple in the `identity_providers` catalog table:
```sql
INSERT INTO identity_providers (code, name, description, protocol, enabled, scopes)
VALUES ('APPLE', 'Apple', 'Sign in with Apple OpenID Connect federated login', 'OIDC', TRUE, 'name email')
ON CONFLICT (code) DO NOTHING;
```

#### [MODIFY] `application.yaml`
- Register `apple` under `spring.security.oauth2.client.registration` and `provider`:
```yaml
spring:
  security:
    oauth2:
      client:
        registration:
          apple:
            client-id: ${APPLE_CLIENT_ID:}
            client-secret: ${APPLE_CLIENT_SECRET:}
            client-name: Apple
            authorization-grant-type: authorization_code
            redirect-uri: "{baseUrl}/login/oauth2/code/{registrationId}"
            scope: openid, name, email
        provider:
          apple:
            authorization-uri: https://appleid.apple.com/auth/authorize
            token-uri: https://appleid.apple.com/auth/token
            jwk-set-uri: https://appleid.apple.com/auth/keys
            user-name-attribute: sub

harborline:
  auth:
    apple:
      team-id: ${APPLE_TEAM_ID:}
      key-id: ${APPLE_KEY_ID:}
      private-key-path: ${APPLE_PRIVATE_KEY_PATH:}
      client-id: ${APPLE_CLIENT_ID:}
      app-bundle-id: ${APPLE_APP_BUNDLE_ID:social.harborline.mobile}
```

#### [NEW] `AppleClientSecretService.java`
- Generates dynamic ES256 client secret JWTs using ECDSA P-256 and `.p8` private key.
- Caches valid client secret for 30 days and automatically rotates before the 6-month Apple ceiling.
- Falls back to `APPLE_CLIENT_SECRET` if explicitly configured.

#### [NEW] `AppleOAuth2RequestEntityConverter.java`
- Custom `OAuth2AuthorizationCodeGrantRequestEntityConverter` injecting the dynamic client secret into token requests to `https://appleid.apple.com/auth/token`.

#### [NEW] `AppleAuthController.java` & `AppleAuthRequest.java`
- REST endpoint `POST /api/v1/auth/apple`:
  - Validates incoming `identityToken` against Apple JWKS keys (`https://appleid.apple.com/auth/keys`).
  - Verifies claims (`iss = https://appleid.apple.com`, `aud = APPLE_CLIENT_ID` or `APPLE_APP_BUNDLE_ID`, `exp > now`).
  - Resolves or creates user via `AccountService.provisionOAuth2User`.
  - Mints and returns Harborline JWT access token.

#### [MODIFY] `FederatedIdentityAuthenticationEntryPoint.java`
- Route `APPLE` provider query to `ApiRoutes.OAUTH2_AUTH_APPLE`:
```diff
       String targetUri =
           switch (provider.toUpperCase()) {
             case "GITHUB" -> ApiRoutes.OAUTH2_AUTH_GITHUB;
             case "GOOGLE" -> ApiRoutes.OAUTH2_AUTH_GOOGLE;
+            case "APPLE" -> ApiRoutes.OAUTH2_AUTH_APPLE;
             default -> null;
           };
```

#### [MODIFY] `SecurityConfig.java`
- Permit unauthenticated access to `ApiRoutes.AUTH_BASE + "/apple"` for mobile token verification.

---

### Component 3: `harborline-infrastructure` & Parent Workflows

#### [MODIFY] `droplet-a-core/docker-compose.prod.yml` & `docker-compose.staging.yml`
- Inject Apple configuration variables into container environment for service `auth`:
  - `APPLE_CLIENT_ID: ${APPLE_CLIENT_ID:-}`
  - `APPLE_CLIENT_SECRET: ${APPLE_CLIENT_SECRET:-}`
  - `APPLE_TEAM_ID: ${APPLE_TEAM_ID:-}`
  - `APPLE_KEY_ID: ${APPLE_KEY_ID:-}`
  - `APPLE_PRIVATE_KEY_PATH: ${APPLE_PRIVATE_KEY_PATH:-}`
  - `APPLE_APP_BUNDLE_ID: ${APPLE_APP_BUNDLE_ID:-social.harborline.mobile}`

#### [MODIFY] `droplet-a-core/.env.production.template`
- Document Apple SSO setup variables and key mounting path (`keys/apple.p8`).

#### [MODIFY] `.github/workflows/deploy-production.yml` & `deploy-staging.yml`
- Pass `APPLE_CLIENT_ID`, `APPLE_CLIENT_SECRET`, `APPLE_TEAM_ID`, and `APPLE_KEY_ID` to `.env.prod` writing step.

---

### Component 4: Web Clients (`harborline-publisher` & `harborline-web`)

#### [MODIFY] `harborline-publisher`:
1. **`auth.service.ts`:**
   - Add `loginWithApple()` and expand `getOAuthUrl(provider: 'github' | 'google' | 'apple')`.
2. **`registration-wizard.service.ts`:**
   - Support `provider: 'google' | 'github' | 'apple'` in `connectSSO()`.
3. **`step-sso.component.html` & `publisher.component.html`:**
   - Add "Continue with Apple" button with Apple SVG icon, black background, and compliant styling.

#### [MODIFY] `harborline-web`:
1. **`auth.service.ts`:**
   - Add `getAppleSsoUrl() { return ApiRoutes.OAUTH2_AUTH_APPLE; }`.
2. **`sso-buttons.component.html` & `.ts`:**
   - Add Apple SSO button component with localized text `btn.sign_in_apple`.

---

## 5. Verification Plan

### Automated Tests
1. **`harborline-common`:**
   - Verify `AuthProvider.fromString("apple") == AuthProvider.APPLE`.
   - Command: `mvn -f harborline-common/pom.xml test`
2. **`harborline-auth`:**
   - **`AppleClientSecretServiceTest`:** Verify ES256 JWT generation with ECDSA key, claim validation (`iss`, `sub`, `aud`, `exp`), and caching.
   - **`AppleAuthControllerTest`:** Mock Apple JWKS and test successful registration, existing user login, expired token rejection (`401`), and wrong audience rejection (`401`).
   - **`OAuth2AuthenticationSuccessHandlerTest`:** Test Apple OIDC login success handler and JWT issuance.
   - Command: `mvn -f harborline-auth/pom.xml test` (Must maintain $\ge 80\%$ test coverage).
3. **Web UIs:**
   - Run unit tests in `harborline-publisher` and `harborline-web`:
     - `npm --prefix harborline-publisher run test -- --run`
     - `npm --prefix harborline-web run test -- --run`

### Manual Verification
1. **Local Web Flow Verification:**
   - Navigate to `https://publisher.harborline.social` (or local simulation).
   - Click "Continue with Apple".
   - Confirm browser redirects to `/oauth2/authorization/apple` -> `appleid.apple.com`.
2. **REST Native Verification:**
   - POST a test Apple identity token to `/api/v1/auth/apple` and assert `200 OK` with valid Harborline session JWT.
