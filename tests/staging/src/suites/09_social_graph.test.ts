import { describe, it, expect, beforeAll, afterAll } from 'vitest';
import { loadConfig } from '../config/env';
import { resolveAuthClients } from '../client/authHelper';
import { ApiClient } from '../client/apiClient';
import { generateRunId } from '../fixtures/testData';

describe('Suite 09: Core Social Graph, Timeline Fan-Out & Comments', () => {
  const config = loadConfig();
  let clientA: ApiClient;
  let clientB: ApiClient;

  const runId = generateRunId();
  const uniqueHashtag = `stagingfanout${runId.replace(/[^a-zA-Z0-9]/g, '').toLowerCase()}`;
  let userAId: string | undefined;
  let userBId: string | undefined;
  let createdPostId: string | undefined;
  let createdCommentId: string | undefined;

  beforeAll(async () => {
    const auth = await resolveAuthClients(config);
    clientA = auth.clientA;
    clientB = auth.clientB;
  });

  afterAll(async () => {
    if (createdCommentId && clientB) {
      try {
        await clientB.delete(`/api/v1/comments/${createdCommentId}`);
      } catch {
        // Ignore cleanup failure
      }
    }
    if (createdPostId && clientA) {
      try {
        await clientA.delete(`/api/v1/posts/${createdPostId}`);
      } catch {
        // Ignore cleanup failure
      }
    }
    if (userAId && clientB) {
      try {
        await clientB.delete(`/api/v1/subscriptions/${userAId}`);
      } catch {
        // Ignore cleanup failure
      }
    }
  });

  it('Resolves authenticated profiles for Tenant A and Tenant B', async () => {
    const profileARes = await clientA.get('/api/v1/profiles/me');
    expect(profileARes.status).toBe(200);
    expect(profileARes.data?.id).toBeTruthy();
    expect(profileARes.data?.username).toBeTruthy();
    userAId = profileARes.data.id;

    const profileBRes = await clientB.get('/api/v1/profiles/me');
    expect(profileBRes.status).toBe(200);
    expect(profileBRes.data?.id).toBeTruthy();
    userBId = profileBRes.data.id;
    expect(userBId).not.toBe(userAId);
  });

  it('Tenant B follows Tenant A and verifies subscription state', async () => {
    expect(userAId).toBeTruthy();
    const subRes = await clientB.post(`/api/v1/subscriptions/${userAId}`, {});
    expect([200, 201]).toContain(subRes.status);

    const statusRes = await clientB.get(`/api/v1/subscriptions/status/${userAId}`);
    expect(statusRes.status).toBe(200);
    expect(statusRes.data).toBe(true);
  });

  it('Tenant A publishes a TEXT post with a hashtag and queries hashtag index', async () => {
    expect(userAId).toBeTruthy();
    const postPayload = {
      authorId: userAId,
      postType: 'TEXT',
      content: {
        text: `Automated staging social graph verification #${uniqueHashtag}`,
        hashtags: [uniqueHashtag],
        mentions: [],
      },
      publishedAt: new Date().toISOString(),
    };

    const createRes = await clientA.post('/api/v1/posts', postPayload);
    expect([200, 201]).toContain(createRes.status);
    expect(createRes.data?.id).toBeTruthy();
    createdPostId = createRes.data.id;

    const hashtagRes = await clientB.get(`/api/v1/posts/hashtag/${uniqueHashtag}`);
    expect(hashtagRes.status).toBe(200);
    expect(Array.isArray(hashtagRes.data)).toBe(true);
    expect(hashtagRes.data.some((p: any) => p.id === createdPostId)).toBe(true);
  });

  it('Asynchronous Valkey/Kvrocks fan-out delivers post to Tenant B personal feed', async () => {
    expect(createdPostId).toBeTruthy();
    let delivered = false;

    for (let attempt = 0; attempt < 12; attempt++) {
      const feedRes = await clientB.get('/api/v1/feeds/me?limit=20');
      if (feedRes.status === 200 && Array.isArray(feedRes.data)) {
        if (feedRes.data.some((item: any) => item.id === createdPostId)) {
          delivered = true;
          break;
        }
      }
      await new Promise((resolve) => setTimeout(resolve, 500));
    }

    expect(delivered).toBe(true);
  });

  it('Tenant B likes and comments on Tenant A post and retrieves comment thread', async () => {
    expect(createdPostId).toBeTruthy();

    const likeRes = await clientB.post(`/api/v1/posts/${createdPostId}/like`, {});
    expect([200, 204]).toContain(likeRes.status);

    const commentRes = await clientB.post('/api/v1/comments', {
      postId: createdPostId,
      text: `Automated staging comment ${runId}`,
    });
    expect([200, 201]).toContain(commentRes.status);
    expect(commentRes.data?.id).toBeTruthy();
    createdCommentId = commentRes.data.id;

    const threadRes = await clientA.get(`/api/v1/comments/post/${createdPostId}`);
    expect(threadRes.status).toBe(200);
    expect(Array.isArray(threadRes.data)).toBe(true);
    expect(threadRes.data.some((c: any) => c.id === createdCommentId)).toBe(true);
  });

  it('Enforces multi-tenant write isolation when Tenant B attempts to delete Tenant A post', async () => {
    expect(createdPostId).toBeTruthy();
    const deleteRes = await clientB.delete(`/api/v1/posts/${createdPostId}`);
    expect([401, 403]).toContain(deleteRes.status);
  });
});
