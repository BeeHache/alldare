# Mobile Number Registration — Design Document

> [!NOTE]
> This is an **architectural design document**, not an implementation plan. It captures flows, data models, security considerations, and open questions so the design is ready when implementation begins.

---

## 1. Goals & Non‑Goals

### Goals
- Allow users to **register and log in using a mobile phone number**
- Verify ownership via **SMS OTP** (one‑time passcode)
- Store phone numbers securely and support **privacy‑respecting contact discovery** for E2EE messaging
- Abstract the SMS delivery behind a **provider‑agnostic interface** so the gateway can be swapped
- Integrate with the existing **`harborline-auth`** and **`harborline-profiles`** services

### Non‑Goals (for v1)
- Voice call verification
- Silent network authentication (carrier‑based)
- WhatsApp / RCS delivery channels (future enhancement)
- Phone‑only auth with no fallback (users should be able to add a passkey or password)

---

## 2. Phone Number Format

All phone numbers are stored and compared in **E.164** format — the international standard:

```
+14155551234    (US)
+447911123456   (UK)
+919876543210   (India)
+5511987654321  (Brazil)
```

### Normalization rules
1. Client parses the user's input using **`libphonenumber`** (Google's library — available for Java, Kotlin, JS)
2. Strip all formatting characters (spaces, dashes, parentheses)
3. Prepend country code if missing (inferred from device locale or user selection)
4. Validate that the result is a valid E.164 number
5. Reject and prompt the user if validation fails
6. **Server re‑validates** — never trust client‑side normalization alone

---

## 3. Registration & Login Flow

### Sequence diagram

```mermaid
sequenceDiagram
    participant Client as Client (App / Web)
    participant Auth as harborline‑auth
    participant DFD as Valkey (cache)
    participant SMS as SMS Gateway
    participant Phone as User's Phone

    Client->>Auth: POST /v1/auth/phone/request<br/>{ phone: "+14155551234" }
    Auth->>Auth: Normalize to E.164<br/>Generate 6‑digit OTP<br/>Generate verificationId (UUID)

    Auth->>DFD: SET otp:{verificationId} "482901" EX 300
    Auth->>DFD: INCR otp_rate:{phoneHash}

    alt Rate limit exceeded
        Auth-->>Client: 429 Too Many Requests
    else Within limits
        Auth->>SMS: Send OTP to +14155551234
        SMS->>Phone: SMS: "Your Harborline code is: 482901"
        Auth-->>Client: 200 { verificationId }
    end

    Client->>Auth: POST /v1/auth/phone/verify<br/>{ verificationId, code: "482901" }
    Auth->>DFD: GET otp:{verificationId}

    alt Code matches
        Auth->>DFD: DEL otp:{verificationId}
        Auth->>Auth: Look up phone in accounts table

        alt New user
            Auth->>Auth: Create account<br/>Issue JWT
            Auth-->>Client: 201 { token, userId, isNewUser: true }
            Note over Client: Redirect to profile setup
        else Existing user
            Auth->>Auth: Issue JWT
            Auth-->>Client: 200 { token, userId, isNewUser: false }
            Note over Client: Redirect to home feed
        end

    else Code mismatch
        Auth->>DFD: INCR otp_attempts:{verificationId}
        alt Attempts ≥ 3
            Auth->>DFD: DEL otp:{verificationId}
            Auth-->>Client: 403 Verification failed (max attempts)
        else Attempts < 3
            Auth-->>Client: 401 Incorrect code
        end
    end
```

### Dual‑purpose endpoints

The same flow handles both registration and login. After OTP verification, the server checks whether the phone number is already associated with an account:

| Scenario | Server behavior | Client redirect |
|----------|----------------|-----------------|
| **New user** (phone not in DB) | Create account → issue JWT → `isNewUser: true` | Profile setup screen |
| **Returning user** (phone in DB) | Issue JWT → `isNewUser: false` | Home feed |
| **Existing user adding phone later** | Settings → same OTP flow → link phone to existing account | Back to settings with confirmation |

---

## 4. OTP Storage & Rate Limiting (Valkey 8.0)

OTPs are ephemeral — Valkey 8.0 is the natural home. No database table needed.

### Key layout

```
# OTP value (5‑minute TTL)
SET otp:{verificationId}           "482901"    EX 300

# Failed attempt counter (same TTL as OTP)
SET otp_attempts:{verificationId}  0           EX 300

# Per‑phone rate limit (max 3 OTPs per hour)
# Key: SHA256(phone_e164 || server_pepper)
INCR  otp_rate:{phoneHash}
EXPIRE otp_rate:{phoneHash} 3600

# Per‑IP rate limit (max 10 OTPs per hour)
INCR  otp_rate:ip:{ipHash}
EXPIRE otp_rate:ip:{ipHash} 3600

# Global cooldown per phone (min 60s between OTPs)
SET otp_cooldown:{phoneHash}       1           EX 60
```

### Rate limiting rules

| Rule | Key | Threshold | Window |
|------|-----|-----------|--------|
| Max verification attempts per OTP | `otp_attempts:{verificationId}` | 3 | Lifetime of OTP (5 min) |
| Min interval between OTPs to same number | `otp_cooldown:{phoneHash}` | 1 | 60 seconds |
| Max OTPs to same number per hour | `otp_rate:{phoneHash}` | 3 | 1 hour |
| Max OTPs from same IP per hour | `otp_rate:ip:{ipHash}` | 10 | 1 hour |
| Max OTPs from same IP per day | `otp_rate:ip_daily:{ipHash}` | 30 | 24 hours |

### OTP generation

```java
// 6‑digit numeric code — cryptographically random
String otp = String.format("%06d", SecureRandom.getInstanceStrong().nextInt(1_000_000));
```

- **6 digits** = 1‑in‑a‑million chance per guess
- **3 attempts max** = 3‑in‑a‑million chance of brute‑force success per OTP
- **5‑minute TTL** = limited attack window

---

## 5. SMS Gateway Abstraction

### Interface

```java
public interface SmsGateway {

    /**
     * Send an OTP code to the given phone number.
     *
     * @param e164Phone  Phone number in E.164 format
     * @param code       The OTP code to deliver
     * @throws SmsDeliveryException if the message could not be sent
     */
    void sendOtp(String e164Phone, String code) throws SmsDeliveryException;
}
```

### Provider implementations

```java
// Swap via Spring profile or config property
@ConditionalOnProperty(name = "sms.provider", havingValue = "twilio")
public class TwilioSmsGateway implements SmsGateway { ... }

@ConditionalOnProperty(name = "sms.provider", havingValue = "aws-sns")
public class AwsSnsGateway implements SmsGateway { ... }

@ConditionalOnProperty(name = "sms.provider", havingValue = "mock")
public class MockSmsGateway implements SmsGateway {
    // Logs OTP to console — used in dev/test
}
```

### Provider comparison

| Provider | Global reach | Approx. cost (US) | Notes |
|----------|-------------|-------------------|-------|
| **Twilio** | 180+ countries | ~$0.0079/SMS | Best docs, largest community |
| **AWS SNS** | 200+ countries | ~$0.00645/SMS | Good if already on AWS |
| **Vonage** | 200+ countries | ~$0.0068/SMS | Strong international delivery |
| **Plivo** | 190+ countries | ~$0.005/SMS | Most cost‑effective |
| **MessageBird** | 190+ countries | ~$0.007/SMS | EU‑based, strong GDPR posture |

### Configuration

```yaml
# application.yaml
sms:
  provider: twilio              # or aws-sns, vonage, plivo, mock
  message-template: "Your Harborline code is: {code}. It expires in 5 minutes."
  twilio:
    account-sid: ${TWILIO_ACCOUNT_SID}
    auth-token: ${TWILIO_AUTH_TOKEN}
    from-number: ${TWILIO_FROM_NUMBER}
```

---

## 6. Security Threat Model

| Threat | Description | Mitigation |
|--------|-------------|------------|
| **SIM swapping** | Attacker convinces carrier to transfer victim's number to a new SIM | Phone number alone is not sufficient for account recovery. Require a passkey, password, or recovery code as a second factor for sensitive actions (password reset, device linking). |
| **SMS interception (SS7)** | Nation‑state or sophisticated attacker intercepts SMS via SS7 vulnerabilities | Offer alternative verification channels in future (WhatsApp, email). Encourage users to add a passkey after registration. OTPs expire quickly (5 min). |
| **Brute‑force OTP** | Attacker guesses the 6‑digit code | 3‑attempt limit per OTP + 5‑minute TTL + rate limits per phone and IP. |
| **Enumeration** | Attacker probes `/auth/phone/request` to discover which numbers are registered | Always return the same `200 { verificationId }` response regardless of whether the number is registered. Only reveal account status after successful OTP verification. |
| **Toll fraud / traffic pumping** | Attacker triggers thousands of OTPs to premium‑rate numbers, earning revenue per SMS | Per‑IP rate limits + per‑phone rate limits + monitor for spikes to high‑cost destinations + country‑level allowlists. |
| **Number recycling** | Carrier reassigns a deactivated number to a new person | On registration with an already‑linked number, require additional verification (e.g., email or passkey from the original account) before unlinking. Show a warning: "This number is linked to an existing account." |
| **Replay attack** | Attacker intercepts and replays a valid OTP | OTP is deleted from Valkey immediately after successful verification (`DEL otp:{verificationId}`). One‑time use enforced. |

---

## 7. Contact Discovery for E2EE Messaging

When phone numbers are the user identity, the app needs to determine which of the user's contacts are also on Harborline.

### Approaches

| Approach | How it works | Privacy | Performance | Recommendation |
|----------|-------------|---------|-------------|----------------|
| **Plaintext upload** | Client sends raw phone numbers; server matches against DB | ❌ Poor — server sees all contacts | ✅ Fast | Not acceptable |
| **Client‑side hashing** | Client sends `SHA256(phone)` for each contact; server matches against stored hashes | ⚠️ Medium — server can brute‑force common numbers (phone space is small) | ✅ Fast | Acceptable for v1 with additional protections |
| **Peppered server‑side hashing** | Server stores `SHA256(phone ∥ secret_pepper)`. Client sends raw numbers over TLS; server hashes and matches. Results returned, inputs discarded. | ⚠️ Medium — server sees numbers briefly but doesn't persist them | ✅ Fast | **Recommended for v1** |
| **Private Set Intersection (PSI)** | Cryptographic protocol — neither side learns more than the intersection | ✅ Best | ❌ Expensive | Future enhancement |

### Recommended flow (peppered hash)

```mermaid
sequenceDiagram
    participant Client
    participant Auth as harborline‑auth
    participant Profiles as harborline‑profiles

    Client->>Auth: POST /v1/contacts/discover<br/>{ phones: ["+1...", "+44...", ...] }
    Note over Auth: Rate limit: max 500 numbers<br/>per request, 3 requests per day

    Auth->>Auth: For each phone:<br/>hash = SHA256(phone || pepper)
    Auth->>Profiles: Batch lookup by phone_hash
    Profiles-->>Auth: Matching userIds + usernames
    Auth-->>Client: { matches: [{ phone, userId, username }] }

    Note over Auth: Raw phone numbers are<br/>NOT persisted or logged
```

### Privacy safeguards

- Raw contact numbers are **processed in memory and never persisted or logged**
- Batch size capped at **500 numbers per request**
- Rate limited to **3 discovery requests per day per user**
- The server pepper is a **deployment secret** rotated periodically
- Users can opt out of discovery: `phone_discoverable = false` in their profile

---

## 8. Data Model Additions

### `harborline-auth` (PostgreSQL)

```sql
-- Add phone fields to existing accounts table
ALTER TABLE accounts ADD COLUMN phone_e164     VARCHAR(20) UNIQUE;
ALTER TABLE accounts ADD COLUMN phone_verified  BOOLEAN DEFAULT FALSE;
ALTER TABLE accounts ADD COLUMN phone_hash      BYTEA;
-- phone_hash = SHA256(phone_e164 || server_pepper)
-- Used for contact discovery without exposing raw numbers

CREATE INDEX idx_accounts_phone_hash ON accounts (phone_hash);
```

### `harborline-profiles` (PostgreSQL)

```sql
-- Display and privacy settings
ALTER TABLE profiles ADD COLUMN phone_display       VARCHAR(20);
-- Formatted for display: "(415) 555‑1234"

ALTER TABLE profiles ADD COLUMN phone_discoverable  BOOLEAN DEFAULT TRUE;
-- If false, this user won't appear in contact discovery results
```

### Valkey 8.0 (ephemeral OTP data)

```
otp:{verificationId}               → "482901"          TTL 300s
otp_attempts:{verificationId}       → 0                 TTL 300s
otp_cooldown:{phoneHash}            → 1                 TTL 60s
otp_rate:{phoneHash}                → counter           TTL 3600s
otp_rate:ip:{ipHash}                → counter           TTL 3600s
otp_rate:ip_daily:{ipHash}          → counter           TTL 86400s
```

---

## 9. REST API Endpoints

All endpoints belong to **`harborline-auth`**.

### Request OTP

```
POST /v1/auth/phone/request
Content-Type: application/json

{
  "phone": "+14155551234"
}

→ 200 { "verificationId": "uuid" }
→ 429 Too Many Requests (rate limited)
```

### Verify OTP

```
POST /v1/auth/phone/verify
Content-Type: application/json

{
  "verificationId": "uuid",
  "code": "482901"
}

→ 201 { "token": "jwt", "userId": "uuid", "isNewUser": true }   (new account)
→ 200 { "token": "jwt", "userId": "uuid", "isNewUser": false }  (existing)
→ 401 Incorrect code
→ 403 Max attempts exceeded
```

### Link phone to existing account (authenticated)

```
POST /v1/auth/phone/link
Authorization: Bearer <jwt>
Content-Type: application/json

{
  "phone": "+14155551234"
}

→ 200 { "verificationId": "uuid" }
```

Then verify with the same `/v1/auth/phone/verify` endpoint.

### Change phone number (authenticated)

```
POST /v1/auth/phone/change
Authorization: Bearer <jwt>
Content-Type: application/json

{
  "newPhone": "+14155559999"
}

→ 200 { "verificationId": "uuid" }
```

Requires OTP verification on the **new** number. After verification:
- Old number is unlinked
- New number is linked
- Contacts are notified (if the user has E2EE messaging enabled)

### Contact discovery (authenticated)

```
POST /v1/contacts/discover
Authorization: Bearer <jwt>
Content-Type: application/json

{
  "phones": ["+14155551234", "+447911123456", ...]
}

→ 200 {
    "matches": [
      { "phone": "+14155551234", "userId": "uuid", "username": "alice" }
    ]
  }
→ 429 Too Many Requests (max 3/day)
```

---

## 10. Number Change & Account Recovery Flows

### Changing your phone number

```mermaid
flowchart TB
    A["User taps 'Change Number'<br/>in Settings"] --> B["Enter new phone number"]
    B --> C["OTP sent to NEW number"]
    C --> D["User enters OTP"]
    D --> E{"OTP valid?"}
    E -->|Yes| F["Unlink old number<br/>Link new number<br/>Update phone_hash"]
    F --> G["Notify E2EE contacts:<br/>'User changed their number'"]
    E -->|No| H["Retry or cancel"]
```

### Account recovery when phone is lost

| Recovery method | Flow |
|----------------|------|
| **Passkey / password** (recommended) | User logs in with passkey or password → re‑links new phone number |
| **Recovery code** | Pre‑generated 16‑character code stored offline by user → one‑time use → re‑links new phone |
| **Email fallback** | If email is on file, send a recovery link → verify → re‑link phone |
| **No recovery method set** | Account is inaccessible. This is by design for E2EE security — the server can't verify identity without a second factor. |

> [!IMPORTANT]
> For an E2EE platform, account recovery must be handled carefully. Making recovery too easy (e.g., "call support and they'll reset it") undermines the security model. Encourage users to set up **at least two** recovery methods (passkey + recovery code) during onboarding.

---

## 11. Testing Strategy

### Unit tests (`harborline-auth`)

| Test | What it verifies |
|------|------------------|
| `PhoneNormalizationTest` | E.164 parsing, edge cases (missing country code, extra characters, invalid numbers) |
| `OtpGenerationTest` | 6‑digit codes, cryptographic randomness, no leading‑zero truncation |
| `RateLimitServiceTest` | Per‑phone, per‑IP, cooldown enforcement |

### Integration tests (`harborline-auth`)

| Test | What it verifies |
|------|------------------|
| `PhoneRegistrationIntegrationTest` | Full flow: request OTP → verify → account created. Uses `MockSmsGateway`. |
| `PhoneLoginIntegrationTest` | Returning user: request OTP → verify → JWT issued, `isNewUser: false`. |
| `RateLimitIntegrationTest` | Valkey-backed rate limiting with Testcontainers. |
| `OtpExpirationTest` | OTP becomes invalid after 5 minutes. |
| `BruteForceProtectionTest` | 3 wrong attempts → OTP invalidated. |
| `EnumerationProtectionTest` | Response is identical for registered and unregistered numbers. |

### Controller tests (`@WebMvcTest`)

| Test | What it verifies |
|------|------------------|
| `PhoneAuthControllerTest` | Request validation, error responses, correct HTTP status codes. Uses `@MockitoBean` for service layer. |

---

## 12. Client Integration Notes

### Mobile (KMP — `harborline-mobile`)

- Use Google's **`libphonenumber`** (Kotlin/JVM) for phone parsing and formatting
- Store the JWT securely (Android Keystore / iOS Keychain)
- Request SMS permission for **auto‑read OTP** on Android (optional UX enhancement via SMS Retriever API)
- Country code picker UI — pre‑populate from device SIM locale

### Web (Angular — `harborline-web`)

- Use **`google-libphonenumber`** (JS port) for parsing
- Country code dropdown with flag icons
- Auto‑focus the OTP input field after SMS is sent
- Show a countdown timer (5:00 → 0:00) for OTP expiry
- "Resend code" button appears after 60‑second cooldown
- Per AGENTS.md: defer HTTP calls — use `queueMicrotask()` in service constructors

---

## 13. Open Questions & Future Decisions

| # | Question | Options | Notes |
|---|----------|---------|-------|
| 1 | **Is phone the primary identity or optional?** | (a) Required for all users (Signal/WhatsApp model). (b) Optional — users can register with email or username and add phone later. | Recommend (b) for flexibility. |
| 2 | **Should phone replace password for login?** | (a) Phone‑only login (OTP each time). (b) Phone for registration, then password/passkey for subsequent logins. (c) Both options available. | Recommend (c). |
| 3 | **Which SMS provider to start with?** | Twilio (best docs, largest community) or Plivo (lowest cost). | Start with Twilio; switch later if cost becomes a concern. |
| 4 | **Auto‑read OTP on Android?** | SMS Retriever API (no SMS permission needed) vs. manual entry. | SMS Retriever is better UX, but adds complexity. Consider for v1.1. |
| 5 | **Contact discovery — opt‑in or default?** | GDPR requires explicit opt‑in for uploading contacts. CCPA is more lenient. | Default to opt‑in with a clear explanation. |
| 6 | **International SMS costs — who pays?** | Some countries charge significantly more ($0.05+ per SMS). Cap free OTPs per user per month? | Set a reasonable global cap (e.g., 10 OTPs/month free) and monitor costs. |
| 7 | **Number porting / change notification** | When a user changes their number, should all E2EE contacts be notified? | Yes — show a system message: "Alice changed their phone number." Safety Number will change. |
| 8 | **Fallback for SMS‑unreachable regions?** | Email OTP, WhatsApp delivery, USSD codes? | Email OTP as the first fallback. WhatsApp delivery as a future enhancement. |
| 9 | **Phone number visibility in profile?** | (a) Always hidden. (b) Visible to contacts only. (c) User‑controlled toggle. | Recommend (c) — default to contacts only. |
| 10 | **Two‑factor authentication later?** | After phone registration, prompt to add a passkey or password as a second recovery method? | Yes — strongly encourage during onboarding. Critical for E2EE account recovery. |
