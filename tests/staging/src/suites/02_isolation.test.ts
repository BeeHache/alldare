import { describe, it, expect, beforeAll, afterAll } from 'vitest';
import { loadConfig } from '../config/env';
import { resolveAuthClients } from '../client/authHelper';
import { ApiClient } from '../client/apiClient';
import { generateRunId, buildShowPayload, buildEpisodePayload } from '../fixtures/testData';

describe('Suite 02: Multi-Tenant Isolation', () => {
  const config = loadConfig();
  let clientA: ApiClient;
  let clientB: ApiClient;

  let createdShowId: string | undefined;
  let createdDraftEpisodeId: string | undefined;
  const runId = generateRunId();

  beforeAll(async () => {
    const auth = await resolveAuthClients(config);
    clientA = auth.clientA;
    clientB = auth.clientB;
  });

  afterAll(async () => {
    // Soft Teardown with safety catch for Creator A entities
    if (createdDraftEpisodeId && clientA) {
      try {
        const delRes = await clientA.delete(`/api/v1/podcasts/episodes/${createdDraftEpisodeId}`);
        if (delRes.status !== 200 && delRes.status !== 204) {
          console.warn(`[WARN] Teardown: Failed to delete episode ${createdDraftEpisodeId}: HTTP ${delRes.status}`);
        }
      } catch (err: any) {
        console.warn(`[WARN] Teardown: Exception deleting episode ${createdDraftEpisodeId}: ${err?.message}`);
      }
    }

    if (createdShowId && clientA) {
      try {
        const delRes = await clientA.delete(`/api/v1/podcasts/shows/${createdShowId}`);
        if (delRes.status !== 200 && delRes.status !== 204) {
          console.warn(`[WARN] Teardown: Failed to delete show ${createdShowId}: HTTP ${delRes.status}`);
        }
      } catch (err: any) {
        console.warn(`[WARN] Teardown: Exception deleting show ${createdShowId}: ${err?.message}`);
      }
    }
  });

  it('Creator A successfully creates a podcast show', async () => {
    const showPayload = buildShowPayload(runId);
    const res = await clientA.post('/api/v1/podcasts/shows', showPayload);
    expect([200, 201]).toContain(res.status);
    expect(res.data.id).toBeTruthy();
    createdShowId = res.data.id;
  });

  it('Creator A creates a draft podcast episode', async () => {
    expect(createdShowId).toBeTruthy();
    const episodePayload = buildEpisodePayload(createdShowId!, runId, true);
    const res = await clientA.post('/api/v1/podcasts/episodes', episodePayload);
    expect([200, 201]).toContain(res.status);
    expect(res.data.id).toBeTruthy();
    createdDraftEpisodeId = res.data.id;
  });

  it("Creator B cannot mutate or update Creator A's draft episode", async () => {
    expect(createdDraftEpisodeId).toBeTruthy();
    const updatePayload = {
      title: `Hijacked Title ${runId}`,
      description: 'Unauthorized modification attempt',
      durationSeconds: 999,
      isDraft: false,
    };
    const res = await clientB.put(`/api/v1/podcasts/episodes/${createdDraftEpisodeId}`, updatePayload);
    // Must be blocked with 403 Forbidden to prevent unauthorized mutation
    expect([403, 404]).toContain(res.status);
  });

  it("Creator B cannot publish Creator A's draft episode", async () => {
    expect(createdDraftEpisodeId).toBeTruthy();
    const res = await clientB.put(`/api/v1/podcasts/episodes/${createdDraftEpisodeId}/publish`);
    // Must be blocked with 403 Forbidden or 404 Not Found
    expect([403, 404]).toContain(res.status);
  });

  it("Creator B cannot delete Creator A's draft episode", async () => {
    expect(createdDraftEpisodeId).toBeTruthy();
    const res = await clientB.delete(`/api/v1/podcasts/episodes/${createdDraftEpisodeId}`);
    // Must be blocked with 403 Forbidden to prevent unauthorized deletion
    expect([403, 404]).toContain(res.status);
  });

  it("Creator B cannot delete Creator A's show", async () => {
    expect(createdShowId).toBeTruthy();
    const res = await clientB.delete(`/api/v1/podcasts/shows/${createdShowId}`);
    // Must be blocked with 403 Forbidden to prevent unauthorized deletion
    expect([403, 404]).toContain(res.status);
  });
});
