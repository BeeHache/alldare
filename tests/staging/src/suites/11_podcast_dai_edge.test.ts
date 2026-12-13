import crypto from 'node:crypto';
import { describe, it, expect, beforeAll, afterAll } from 'vitest';
import { loadConfig } from '../config/env';
import { resolveAuthClients } from '../client/authHelper';
import { ApiClient } from '../client/apiClient';
import { generateRunId } from '../fixtures/testData';

const EXPECTED_AD_BYTES = 15189 * 3; // 45,567 bytes (>= 32,000 DAI impression threshold)
const EXPECTED_EPISODE_BYTES = 15189 * 4; // 60,756 bytes

function signEdgeHmac(secret: string, method: string, path: string, body: string): {
  timestamp: string;
  signature: string;
} {
  const timestamp = String(Math.floor(Date.now() / 1000));
  const bodyHash = crypto.createHash('sha256').update(body, 'utf8').digest('hex');
  const canonical = `${timestamp}\n${method.toUpperCase()}\n${path}\n${bodyHash}`;
  const signature = crypto.createHmac('sha256', secret).update(canonical, 'utf8').digest('hex');
  return { timestamp, signature };
}

describe('Suite 11: Podcast DAI Edge Stitching & Telemetry', () => {
  const config = loadConfig();
  const edgeSecret = process.env.EDGE_WORKER_HMAC_SECRET || process.env.GATEWAY_INTERNAL_SECRET || '';
  const podcastsOrigin = process.env.STAGING_PODCASTS_URL || 'https://podcasts-staging.alldare.online';

  let clientA: ApiClient;
  let createdShowId: string | undefined;
  let createdEpisodeId: string | undefined;
  let manifestAdBytes = EXPECTED_AD_BYTES;
  let manifestEpisodeBytes = EXPECTED_EPISODE_BYTES;
  const runId = generateRunId();
  const showSlug = `dai-edge-show-${runId}`;

  beforeAll(async () => {
    const auth = await resolveAuthClients(config);
    clientA = auth.clientA;

    const showRes = await clientA.post('/api/v1/podcasts/shows', {
      title: `DAI Edge Test Show ${runId}`,
      slug: showSlug,
      description: `Automated Cloudflare DAI E2E test show ${runId}`,
      category: 'Technology',
      authorName: 'DAI Test Bot',
      email: 'dai-test@alldare.online',
      isPublic: true,
      showType: 'AUDIO',
    });
    if (showRes.status === 201 || showRes.status === 200) {
      createdShowId = showRes.data?.id;
    }

    if (createdShowId) {
      const epPayload = {
        showId: createdShowId,
        title: `DAI Episode 1 - ${runId}`,
        description: 'Cloudflare Worker DAI stitch validation',
        mediaUrl: 'public/dai-test-episode.mp3',
        mediaType: 'audio/mpeg',
        durationSeconds: 15,
        fileSizeBytes: EXPECTED_EPISODE_BYTES,
        isDraft: false,
      };
      let epRes = await clientA.post('/api/v1/podcasts/episodes', epPayload);
      if (epRes.status !== 201 && epRes.status !== 200) {
        // Retry once in case alldare-podcasts hit a 5s cold-start gRPC deadline on first write
        epRes = await clientA.post('/api/v1/podcasts/episodes', epPayload);
      }
      if (epRes.status === 201 || epRes.status === 200) {
        createdEpisodeId = epRes.data?.id;
        await clientA.post(`/api/v1/podcasts/episodes/${createdEpisodeId}/publish`);
      }
    }
  });

  afterAll(async () => {
    if (createdEpisodeId && clientA) {
      try {
        await clientA.delete(`/api/v1/podcasts/episodes/${createdEpisodeId}`);
      } catch {
        // Ignore cleanup failure
      }
    }
    if (createdShowId && clientA) {
      try {
        await clientA.delete(`/api/v1/podcasts/shows/${createdShowId}`);
      } catch {
        // Ignore cleanup failure
      }
    }
  });

  it('Rejects unauthenticated /podcasts/internal/edge-manifest requests with 401', async () => {
    expect(createdEpisodeId).toBeTruthy();
    const res = await fetch(`${podcastsOrigin}/podcasts/internal/edge-manifest/${createdEpisodeId}`, {
      method: 'GET',
      headers: { Accept: 'application/json' },
    });
    expect(res.status).toBe(401);
  });

  it('Returns signed DAI edge-manifest with resolved adUrl and adBytes > 0', async () => {
    expect(createdEpisodeId).toBeTruthy();
    expect(edgeSecret).toBeTruthy();

    const path = `/podcasts/internal/edge-manifest/${createdEpisodeId}`;
    const { timestamp, signature } = signEdgeHmac(edgeSecret, 'GET', path, '');
    const res = await fetch(`${podcastsOrigin}${path}?subscriber=false&bucket=staging-test`, {
      method: 'GET',
      headers: {
        Accept: 'application/json',
        'X-Alldare-Edge-Timestamp': timestamp,
        'X-Alldare-Edge-Signature': signature,
      },
    });

    expect(res.status).toBe(200);
    const manifest = (await res.json()) as {
      episodeId: string;
      episodeUrl: string;
      episodeBytes: number;
      adUrl?: string | null;
      adBytes?: number;
    };

    expect(manifest.episodeId).toBe(createdEpisodeId);
    expect(manifest.episodeUrl).toContain('public/dai-test-episode.mp3');
    expect(manifest.episodeBytes).toBe(EXPECTED_EPISODE_BYTES);
    expect(manifest.adUrl).toContain('public/dai-test-ad.mp3');
    expect(manifest.adBytes).toBe(EXPECTED_AD_BYTES);

    manifestEpisodeBytes = manifest.episodeBytes;
    manifestAdBytes = manifest.adBytes || EXPECTED_AD_BYTES;
  });

  it('Streams stitched ad + episode audio via Cloudflare Edge Worker with exact Content-Length', async () => {
    expect(createdEpisodeId).toBeTruthy();
    const totalExpected = manifestAdBytes + manifestEpisodeBytes;

    const res = await fetch(`${podcastsOrigin}/podcasts/stream/${createdEpisodeId}.mp3`, {
      method: 'GET',
      headers: { Accept: 'audio/mpeg, */*' },
    });

    expect(res.status).toBe(200);
    expect(res.headers.get('content-type') || '').toContain('audio/mpeg');
    expect(res.headers.get('accept-ranges')).toBe('bytes');
    expect(res.headers.get('content-length')).toBe(String(totalExpected));

    const body = await res.arrayBuffer();
    expect(body.byteLength).toBe(totalExpected);
  });

  it('Supports HTTP 206 Range slicing across the ad/episode stitch boundary', async () => {
    expect(createdEpisodeId).toBeTruthy();
    const totalExpected = manifestAdBytes + manifestEpisodeBytes;

    // 1. Slice inside pre-roll ad
    const adSliceRes = await fetch(`${podcastsOrigin}/podcasts/stream/${createdEpisodeId}.mp3`, {
      method: 'GET',
      headers: { Range: 'bytes=0-4095' },
    });
    expect(adSliceRes.status).toBe(206);
    expect(adSliceRes.headers.get('content-range')).toBe(`bytes 0-4095/${totalExpected}`);
    expect((await adSliceRes.arrayBuffer()).byteLength).toBe(4096);

    // 2. Slice spanning the exact boundary between ad and episode
    const crossStart = manifestAdBytes - 512;
    const crossEnd = manifestAdBytes + 511;
    const crossSliceRes = await fetch(`${podcastsOrigin}/podcasts/stream/${createdEpisodeId}.mp3`, {
      method: 'GET',
      headers: { Range: `bytes=${crossStart}-${crossEnd}` },
    });
    expect(crossSliceRes.status).toBe(206);
    expect(crossSliceRes.headers.get('content-range')).toBe(
      `bytes ${crossStart}-${crossEnd}/${totalExpected}`
    );
    expect((await crossSliceRes.arrayBuffer()).byteLength).toBe(1024);
  });

  it('Accepts HMAC-signed DAI edge-telemetry and keeps statistics healthy', async () => {
    expect(createdEpisodeId).toBeTruthy();
    expect(edgeSecret).toBeTruthy();

    const path = '/podcasts/internal/edge-telemetry';
    const payload = JSON.stringify({
      episodeId: createdEpisodeId,
      showId: createdShowId,
      episodeBytesServed: manifestEpisodeBytes,
      totalEpisodeBytes: manifestEpisodeBytes,
      rangeStart: 0,
      rangeEnd: manifestEpisodeBytes - 1,
      adServed: true,
      adId: '33333333-3333-3333-3333-333333333333',
      adBytesServed: manifestAdBytes,
      userAgent: 'Alldare-Staging-DAI-Test/1.0',
    });

    const { timestamp, signature } = signEdgeHmac(edgeSecret, 'POST', path, payload);
    const telemetryRes = await fetch(`${podcastsOrigin}${path}`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'X-Alldare-Edge-Timestamp': timestamp,
        'X-Alldare-Edge-Signature': signature,
      },
      body: payload,
    });
    expect([200, 202, 204]).toContain(telemetryRes.status);

    const statsRes = await clientA.get('/api/v1/statistics/summary');
    expect(statsRes.status).toBe(200);
    expect(typeof statsRes.data?.totalRegisteredUsers).toBe('number');
  });
});
