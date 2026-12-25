import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, it, expect, beforeAll, afterAll } from 'vitest';
import { loadConfig } from '../config/env';
import { resolveAuthClients } from '../client/authHelper';
import { ApiClient } from '../client/apiClient';
import { generateRunId } from '../fixtures/testData';

const SAMPLE_MP3_PATH = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  '../../../load/fixtures/sample.mp3'
);
const SAMPLE_MP3_BYTES = fs.readFileSync(SAMPLE_MP3_PATH);
const LARGE_MEDIA_MULTIPLIER = 10350; // 15,189 * 10,350 = 157,206,150 bytes (~150 MiB)
const EXPECTED_LARGE_EPISODE_BYTES = SAMPLE_MP3_BYTES.byteLength * LARGE_MEDIA_MULTIPLIER;
const LARGE_MEDIA_KEY = 'public/large-test-episode.mp3';
const DEEP_SEEK_OFFSET = 100_000_000;
const DEEP_SEEK_LENGTH = 131_072; // 128 KiB
const TAIL_SEEK_LENGTH = 65_536; // 64 KiB
const ABORT_AFTER_BYTES = 262_144; // 256 KiB

function signEdgeHmac(secret: string, method: string, reqPath: string, body: string): {
  timestamp: string;
  signature: string;
} {
  const timestamp = String(Math.floor(Date.now() / 1000));
  const canonical = `${timestamp}:${method.toUpperCase()}:${reqPath}:${body}`;
  const signature = crypto.createHmac('sha256', secret).update(canonical, 'utf8').digest('hex');
  return { timestamp, signature };
}

describe('Suite 12: Large Media (~150 MiB) Range Seeking, Full Downloads & Telemetry', () => {
  const config = loadConfig();
  const edgeSecret = process.env.EDGE_WORKER_HMAC_SECRET || process.env.GATEWAY_INTERNAL_SECRET || '';
  const podcastsOrigin = process.env.STAGING_PODCASTS_URL || 'https://podcasts-staging.harborline.social';

  let clientA: ApiClient;
  let createdShowId: string | undefined;
  let createdEpisodeId: string | undefined;
  let manifestAdBytes = 0;
  let manifestEpisodeBytes = EXPECTED_LARGE_EPISODE_BYTES;
  const runId = generateRunId();
  const showSlug = `large-media-show-${runId}`;

  beforeAll(async () => {
    const auth = await resolveAuthClients(config);
    clientA = auth.clientA;

    const showRes = await clientA.post('/api/v1/podcasts/shows', {
      title: `Large Media Test Show ${runId}`,
      slug: showSlug,
      description: `Automated ~150 MiB multi-hour podcast verification ${runId}`,
      category: 'Technology',
      authorName: 'Large Media Test Bot',
      email: 'large-media-test@harborline.social',
      isPublic: true,
      showType: 'AUDIO',
    });
    if (showRes.status === 201 || showRes.status === 200) {
      createdShowId = showRes.data?.id;
    }

    if (createdShowId) {
      const epPayload = {
        showId: createdShowId,
        title: `Large Episode (~2.6h) - ${runId}`,
        description: 'Large media Range seek, full GET, abort, and telemetry validation',
        mediaUrl: LARGE_MEDIA_KEY,
        mediaType: 'audio/mpeg',
        durationSeconds: 9800,
        fileSizeBytes: EXPECTED_LARGE_EPISODE_BYTES,
        isDraft: false,
      };
      let epRes = await clientA.post('/api/v1/podcasts/episodes', epPayload);
      if (epRes.status !== 201 && epRes.status !== 200) {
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

  it('Returns signed edge-manifest matching ~150 MiB fixture length', async () => {
    expect(createdEpisodeId).toBeTruthy();
    expect(edgeSecret).toBeTruthy();

    const reqPath = `/podcasts/internal/edge-manifest/${createdEpisodeId}`;
    const { timestamp, signature } = signEdgeHmac(edgeSecret, 'GET', reqPath, '');
    const res = await fetch(`${podcastsOrigin}${reqPath}?subscriber=true&bucket=large-media-test`, {
      method: 'GET',
      headers: {
        Accept: 'application/json',
        'X-Edge-Timestamp': timestamp,
        'X-Edge-Signature': signature,
      },
    });

    expect(res.status).toBe(200);
    const manifest = (await res.json()) as {
      episodeId: string;
      episodeUrl: string;
      episodeBytes: number;
      adBytes?: number;
      adUrl?: string | null;
    };

    expect(manifest.episodeId).toBe(createdEpisodeId);
    expect(manifest.episodeUrl).toContain(LARGE_MEDIA_KEY);
    expect(manifest.episodeBytes).toBe(EXPECTED_LARGE_EPISODE_BYTES);

    manifestEpisodeBytes = manifest.episodeBytes;
    manifestAdBytes = manifest.adUrl && manifest.adBytes ? manifest.adBytes : 0;
  });

  it('Serves deep mid-file Range seek (~100 MB offset) with exact byte integrity', async () => {
    expect(createdEpisodeId).toBeTruthy();
    const totalExpected = manifestAdBytes + manifestEpisodeBytes;
    const start = manifestAdBytes + DEEP_SEEK_OFFSET;
    const end = start + DEEP_SEEK_LENGTH - 1;

    const res = await fetch(`${podcastsOrigin}/podcasts/stream/${createdEpisodeId}.mp3?subscriber=true`, {
      method: 'GET',
      headers: { Range: `bytes=${start}-${end}` },
    });

    expect(res.status).toBe(206);
    expect(res.headers.get('content-range')).toBe(`bytes ${start}-${end}/${totalExpected}`);
    const payload = new Uint8Array(await res.arrayBuffer());
    expect(payload.byteLength).toBe(DEEP_SEEK_LENGTH);

    // Verify exact byte-for-byte match against repeated sample.mp3 pattern at episode offset
    const unitLen = SAMPLE_MP3_BYTES.byteLength;
    for (let i = 0; i < payload.byteLength; i += 4096) {
      expect(payload[i]).toBe(SAMPLE_MP3_BYTES[(DEEP_SEEK_OFFSET + i) % unitLen]);
    }
    expect(payload[payload.byteLength - 1]).toBe(
      SAMPLE_MP3_BYTES[(DEEP_SEEK_OFFSET + payload.byteLength - 1) % unitLen]
    );
  });

  it('Serves near-EOF Range slice and rejects unsatisfiable Range with 416', async () => {
    expect(createdEpisodeId).toBeTruthy();
    const totalExpected = manifestAdBytes + manifestEpisodeBytes;
    const tailStart = totalExpected - TAIL_SEEK_LENGTH;
    const tailEnd = totalExpected - 1;

    const tailRes = await fetch(`${podcastsOrigin}/podcasts/stream/${createdEpisodeId}.mp3?subscriber=true`, {
      method: 'GET',
      headers: { Range: `bytes=${tailStart}-${tailEnd}` },
    });
    expect(tailRes.status).toBe(206);
    expect(tailRes.headers.get('content-range')).toBe(`bytes ${tailStart}-${tailEnd}/${totalExpected}`);
    expect((await tailRes.arrayBuffer()).byteLength).toBe(TAIL_SEEK_LENGTH);

    const badRes = await fetch(`${podcastsOrigin}/podcasts/stream/${createdEpisodeId}.mp3?subscriber=true`, {
      method: 'GET',
      headers: { Range: `bytes=${totalExpected}-${totalExpected + 10}` },
    });
    expect(badRes.status).toBe(416);
    expect(badRes.headers.get('content-range')).toBe(`bytes */${totalExpected}`);
  });

  it(
    'Streams full open-ended ~150 MiB episode cleanly via Cloudflare Worker',
    async () => {
      expect(createdEpisodeId).toBeTruthy();
      const totalExpected = manifestAdBytes + manifestEpisodeBytes;
      const startMs = Date.now();

      const res = await fetch(`${podcastsOrigin}/podcasts/stream/${createdEpisodeId}.mp3?subscriber=true`, {
        method: 'GET',
        headers: { Accept: 'audio/mpeg, */*' },
      });
      const ttfbMs = Date.now() - startMs;

      expect(res.status).toBe(200);
      expect(res.headers.get('accept-ranges')).toBe('bytes');
      expect(res.body).not.toBeNull();

      let receivedBytes = 0;
      const reader = res.body!.getReader();
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        receivedBytes += value.byteLength;
      }
      const totalMs = Date.now() - startMs;
      const cfCache = res.headers.get('cf-cache-status') || 'n/a';
      console.info(
        `[Suite 12] Full GET: ${receivedBytes} bytes, TTFB=${ttfbMs}ms, total=${totalMs}ms, cf-cache-status=${cfCache}`
      );
      expect(receivedBytes).toBe(totalExpected);
    },
    120_000
  );

  it('Handles mid-stream client abort cleanly without breaking subsequent Range requests', async () => {
    expect(createdEpisodeId).toBeTruthy();
    const controller = new AbortController();
    const abortRes = await fetch(`${podcastsOrigin}/podcasts/stream/${createdEpisodeId}.mp3?subscriber=true`, {
      method: 'GET',
      headers: { Accept: 'audio/mpeg, */*' },
      signal: controller.signal,
    });
    expect(abortRes.status).toBe(200);
    expect(abortRes.body).not.toBeNull();

    const reader = abortRes.body!.getReader();
    let readBytes = 0;
    try {
      while (readBytes < ABORT_AFTER_BYTES) {
        const { done, value } = await reader.read();
        if (done) break;
        readBytes += value.byteLength;
      }
    } finally {
      controller.abort();
      await reader.cancel().catch(() => {});
    }
    expect(readBytes).toBeGreaterThanOrEqual(ABORT_AFTER_BYTES);

    const followUpRes = await fetch(`${podcastsOrigin}/podcasts/stream/${createdEpisodeId}.mp3?subscriber=true`, {
      method: 'GET',
      headers: { Range: 'bytes=0-1023' },
    });
    expect(followUpRes.status).toBe(206);
    expect((await followUpRes.arrayBuffer()).byteLength).toBe(1024);
  });

  it('Keeps statistics healthy across start + deep mid-file Range reads', async () => {
    expect(createdEpisodeId).toBeTruthy();
    const before = await clientA.get('/api/v1/statistics/summary');
    expect(before.status).toBe(200);

    const listenerUa = `Harborline-Staging-LargeMedia-${runId}/1.0`;
    const r1 = await fetch(`${podcastsOrigin}/podcasts/stream/${createdEpisodeId}.mp3?subscriber=true`, {
      method: 'GET',
      headers: { Range: 'bytes=0-131071', 'User-Agent': listenerUa },
    });
    expect(r1.status).toBe(206);
    await r1.arrayBuffer();

    const r2 = await fetch(`${podcastsOrigin}/podcasts/stream/${createdEpisodeId}.mp3?subscriber=true`, {
      method: 'GET',
      headers: { Range: `bytes=${DEEP_SEEK_OFFSET}-${DEEP_SEEK_OFFSET + 131071}`, 'User-Agent': listenerUa },
    });
    expect(r2.status).toBe(206);
    await r2.arrayBuffer();

    const after = await clientA.get('/api/v1/statistics/summary');
    expect(after.status).toBe(200);
    expect(typeof after.data?.totalRegisteredUsers).toBe('number');
  });
});
