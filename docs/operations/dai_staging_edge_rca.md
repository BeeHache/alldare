# Root Cause Analysis: Staging Cloudflare DAI Edge Stream Partial Delivery

**Date:** 2026-12-14  
**Scope:** `tests/staging/src/suites/11_podcast_dai_edge.test.ts` (Suite 11) against `alldare-podcast-edge-staging`  
**Status:** `43/45` staging functional tests passing (`10/11` suites green); `2/5` tests failing in Suite 11.

---

## 1. Summary

During end-to-end staging verification of Cloudflare Dynamic Audio Insertion (DAI), the Cloudflare Worker (`alldare-podcast-edge-staging`, version `178cc036-e35a-44b6-a552-6881de6422dc`) successfully intercepted `/podcasts/stream/{episodeId}.mp3`, fetched the signed manifest from `alldare-podcasts`, computed the `106,323`-byte stitch plan (`45,567` ad bytes + `60,756` episode bytes), and streamed the pre-roll ad (`bytes 0-4095/106323` returned `4,096` bytes).

However, **2 tests failed** in Suite 11:
1. `Streams stitched ad + episode audio via Cloudflare Edge Worker with exact Content-Length` (`Content-Length` was `null`).
2. `Supports HTTP 206 Range slicing across the ad/episode stitch boundary` (`bytes 45055-46078/106323` returned `512` bytes instead of `1,024` bytes — only the ad half was delivered).

---

## 2. Root Causes

### Root Cause 1 (Primary): `CDN_BASE_URL` in Snapshot `.env` Overrides `ALLDARE_PODCASTS_PUBLIC_CDN_BASE_URL`
- **Where:** `alldare-infrastructure/droplet-a-core/docker-compose.staging.yml` (line 407)
  ```yaml
  ALLDARE_PODCASTS_PUBLIC_CDN_BASE_URL: ${CDN_BASE_URL:-https://${DO_SPACES_BUCKET:-alldare-media-staging}.${DO_SPACES_REGION:-nyc3}.cdn.digitaloceanspaces.com}
  ```
- **What happened:**
  - The staging golden snapshot `.env` defines `CDN_BASE_URL=https://media-staging.alldare.online`.
  - Because Compose evaluates `${CDN_BASE_URL:-...}` as `https://media-staging.alldare.online`, `alldare-podcasts` resolved `public/dai-test-episode.mp3` to `https://media-staging.alldare.online/public/dai-test-episode.mp3`.
  - `https://media-staging.alldare.online` is a Cloudflare-proxied CNAME (`media-staging.alldare.online -> cdn-staging.alldare.online -> alldare-media-staging.nyc3.cdn.digitaloceanspaces.com`) without a custom-domain cert configured on DigitalOcean Spaces CDN, so DO Spaces rejects requests with `Host: media-staging.alldare.online` with **`HTTP/2 403`**.
  - Meanwhile, `STAGING_DAI_AD_MEDIA_URL` in `alldare-ads` pointed directly to `https://alldare-media-staging.nyc3.cdn.digitaloceanspaces.com/public/dai-test-ad.mp3`, which returned **`HTTP/2 200`** (`45,567` bytes, `accept-ranges: bytes`).
  - As a result, inside `streamSegmentsWithByteTracking()` (`podcast-stream-worker/src/index.ts`), the `ad` segment succeeded (`512` bytes of the cross-boundary slice) and the `episode` segment failed with `403`, aborting the stream early.

### Root Cause 2 (Test Assertion): Cloudflare `200 OK` `TransformStream` Uses Chunked Encoding
- **Where:** `tests/staging/src/suites/11_podcast_dai_edge.test.ts` (line 147)
- **What happened:**
  - On `200 OK` responses backed by a `TransformStream` (`readable` without a pre-buffered body), Cloudflare Workers omits `Content-Length` and streams with `Transfer-Encoding: chunked`.
  - `11_podcast_dai_edge.test.ts` asserted `expect(res.headers.get('content-length')).toBe('106323')`, which received `null`. (Exact total length `106323` is already verified by `Content-Range: bytes .../.../106323` on `206` responses and `body.byteLength === 106323` on `200`.)

### Root Cause 3 (Operational): `CLOUDFLARE_API_TOKEN` Shadows Wrangler OAuth in `deploy-cloudflare-worker.sh`
- **Where:** `scripts/cloud/deploy-cloudflare-worker.sh` (line 72) and `.env.cloud`
- **What happened:**
  - `CLOUDFLARE_API_TOKEN` in `.env.cloud` (token `d78096094ad08cc2b9795cc674fbfb42`) returns `Authentication error [code: 10000]` on `/accounts/274944abe2e83938607aa4ef1acbe3ae/workers/scripts` (missing `Account -> Workers Scripts -> Edit`).
  - `deploy-cloudflare-worker.sh` exports `CLOUDFLARE_API_TOKEN`, which causes Wrangler to use that token instead of the local `wrangler login` OAuth session, so `staging.sh up` skips/warns on Worker deployment unless run with `env -u CLOUDFLARE_API_TOKEN`.

---

## 3. Remediation Plan

1. **`alldare-infrastructure/droplet-a-core/docker-compose.staging.yml` (line 407):**
   - Change `ALLDARE_PODCASTS_PUBLIC_CDN_BASE_URL` to:
     ```yaml
     ALLDARE_PODCASTS_PUBLIC_CDN_BASE_URL: ${ALLDARE_PODCASTS_PUBLIC_CDN_BASE_URL:-https://${DO_SPACES_BUCKET:-alldare-media-staging}.${DO_SPACES_REGION:-nyc3}.cdn.digitaloceanspaces.com}
     ```
     so it is not overridden by `CDN_BASE_URL` in the snapshot `.env`.
2. **`tests/staging/src/suites/11_podcast_dai_edge.test.ts` (line 147):**
   - Assert `body.byteLength === totalExpected` on the `200 OK` full-stream test and only assert `Content-Length` when present (allowing `Transfer-Encoding: chunked`).
3. **Cloudflare Worker Auth (`scripts/cloud/deploy-cloudflare-worker.sh` / `.env.cloud`):**
   - Either grant `Account -> Workers Scripts -> Edit` (plus `Zone -> Workers Routes -> Edit`) to `CLOUDFLARE_API_TOKEN` in `.env.cloud`, or update `deploy-cloudflare-worker.sh` to fall back to Wrangler's OAuth session if `CLOUDFLARE_API_TOKEN` fails `/workers/scripts`.
