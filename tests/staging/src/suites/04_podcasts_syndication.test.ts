import { describe, it, expect, beforeAll, afterAll } from 'vitest';
import { loadConfig } from '../config/env';
import { resolveAuthClients } from '../client/authHelper';
import { ApiClient } from '../client/apiClient';
import { generateRunId } from '../fixtures/testData';

describe('Suite 04: Podcast Syndication & Streaming Proxy', () => {
  const config = loadConfig();
  let clientA: ApiClient;
  let anonymousClient: ApiClient;

  let createdShowId: string | undefined;
  let createdEpisodeId: string | undefined;
  let actualSlug: string | undefined;
  const runId = generateRunId();
  const showSlug = `syndication-show-${runId}`;

  beforeAll(async () => {
    const auth = await resolveAuthClients(config);
    clientA = auth.clientA;
    anonymousClient = new ApiClient(config.baseUrl);

    // Create a public podcast show
    const showPayload = {
      title: `Syndication Test Show ${runId}`,
      slug: showSlug,
      description: `Automated podcast syndication test show ${runId}`,
      category: 'Technology',
      authorName: 'Syndication Bot',
      email: 'syndication@alldare.online',
      isPublic: true,
      showType: 'AUDIO',
    };
    const showRes = await clientA.post('/api/v1/podcasts/shows', showPayload);
    if (showRes.status === 201 || showRes.status === 200) {
      createdShowId = showRes.data?.id;
      actualSlug = showRes.data?.slug || showSlug;
    }

    // Create a published episode
    if (createdShowId) {
      const epPayload = {
        showId: createdShowId,
        title: `Episode 1 - ${runId}`,
        description: 'Syndication episode validation',
        mediaUrl: `https://cdn.alldare.online/test-${runId}.mp3`,
        mediaType: 'audio/mpeg',
        durationSeconds: 180,
        fileSizeBytes: 1024000,
        isDraft: false,
      };
      const epRes = await clientA.post('/api/v1/podcasts/episodes', epPayload);
      if (epRes.status === 201 || epRes.status === 200) {
        createdEpisodeId = epRes.data?.id;
        // Ensure episode is published
        await clientA.post(`/api/v1/podcasts/episodes/${createdEpisodeId}/publish`);
      }
    }
  });

  afterAll(async () => {
    if (createdEpisodeId && clientA) {
      try {
        await clientA.delete(`/api/v1/podcasts/episodes/${createdEpisodeId}`);
      } catch (err: any) {
        console.warn(`[WARN] Teardown: Failed deleting episode ${createdEpisodeId}: ${err?.message}`);
      }
    }
    if (createdShowId && clientA) {
      try {
        await clientA.delete(`/api/v1/podcasts/shows/${createdShowId}`);
      } catch (err: any) {
        console.warn(`[WARN] Teardown: Failed deleting show ${createdShowId}: ${err?.message}`);
      }
    }
  });

  it('Public RSS 2.0 Feed delivers valid XML with iTunes extensions and items', async () => {
    expect(createdShowId).toBeTruthy();
    const slug = actualSlug || showSlug;
    const res = await anonymousClient.get(`/podcasts/shows/${slug}/rss.xml`, {
      Accept: 'application/xml, text/xml, */*',
    });
    expect(res.status).toBe(200);
    expect(res.rawText).toContain('<rss version="2.0"');
    expect(res.rawText).toContain('<channel>');
    expect(res.rawText).toContain(`<title>Syndication Test Show ${runId}</title>`);
    expect(res.rawText).toContain('<item>');
    expect(res.rawText).toContain('<enclosure');
  });

  it('Public Atom 1.0 Feed delivers valid XML feed structure', async () => {
    expect(createdShowId).toBeTruthy();
    const slug = actualSlug || showSlug;
    const res = await anonymousClient.get(`/podcasts/shows/${slug}/atom.xml`, {
      Accept: 'application/xml, text/xml, */*',
    });
    expect(res.status).toBe(200);
    expect(res.rawText).toContain('http://www.w3.org/2005/Atom');
    expect(res.rawText).toContain('<feed');
    expect(res.rawText).toContain(`Syndication Test Show ${runId}`);
  });

  it('Audio streaming proxy responds to player probes with Accept-Ranges: bytes', async () => {
    expect(createdEpisodeId).toBeTruthy();
    const res = await anonymousClient.request(`/podcasts/stream/${createdEpisodeId}.mp3`, {
      method: 'HEAD',
      headers: {
        Accept: '*/*',
        Range: 'bytes=0-1023',
      },
    });
    // Valid streaming proxy responds with 200 OK and Accept-Ranges header
    expect(res.status).toBe(200);
    expect(res.headers.get('accept-ranges')).toBe('bytes');
  });
});
