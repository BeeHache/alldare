import { describe, it, expect, beforeAll } from 'vitest';
import { loadConfig } from '../config/env';
import { resolveAuthClients } from '../client/authHelper';
import { ApiClient } from '../client/apiClient';

describe('Suite 06: Analytics & ClickHouse Telemetry Ingress', () => {
  const config = loadConfig();
  let clientA: ApiClient;
  let anonymousClient: ApiClient;

  beforeAll(async () => {
    const auth = await resolveAuthClients(config);
    clientA = auth.clientA;
    anonymousClient = new ApiClient(config.baseUrl);
  });

  it('Creator A retrieves platform analytics summary with metrics schema', async () => {
    const res = await clientA.get('/api/v1/statistics/summary');
    expect(res.status).toBe(200);
    expect(res.data).toBeTypeOf('object');
    expect(res.data).toHaveProperty('totalRegisteredUsers');
    expect(res.data).toHaveProperty('totalPosts');
    expect(typeof res.data.totalRegisteredUsers).toBe('number');
  });

  it('Trending hashtags endpoint returns structured array', async () => {
    const res = await clientA.get('/api/v1/statistics/hashtags/trending');
    expect(res.status).toBe(200);
    expect(Array.isArray(res.data)).toBe(true);
  });

  it('Trending creators endpoint returns structured array', async () => {
    const res = await clientA.get('/api/v1/statistics/creators/trending');
    expect(res.status).toBe(200);
    expect(Array.isArray(res.data)).toBe(true);
  });

  it('Unauthenticated requests to protected statistics are blocked with 401', async () => {
    const res = await anonymousClient.get('/api/v1/statistics/summary');
    expect(res.status).toBe(401);
  });
});
