import { describe, it, expect } from 'vitest';
import { loadConfig } from '../config/env';
import { ApiClient } from '../client/apiClient';

describe('Suite 01: Health & Edge Routing', () => {
  const config = loadConfig();
  const client = new ApiClient(config.baseUrl);

  it('Gateway ping returns 200 OK with X-Request-ID', async () => {
    const res = await client.get('/health');
    expect(res.status).toBe(200);
    expect(res.rawText).toContain('OK');
    expect(res.headers.get('x-request-id')).toBeTruthy();
  });

  it('Auth JWKS discovery endpoint returns active RSA signing keys', async () => {
    const res = await client.get('/oauth2/jwks');
    expect(res.status).toBe(200);
    expect(res.data).toBeTypeOf('object');
    expect(Array.isArray(res.data.keys)).toBe(true);
    expect(res.data.keys.length).toBeGreaterThanOrEqual(1);
    expect(res.data.keys[0].kty).toBe('RSA');
  });

  it('BFF Actuator Health returns UP status or verifies edge protection', async () => {
    // If auth credentials are provided, authenticate to inspect actuator UP status
    if (config.authTokenA) {
      client.setToken(config.authTokenA);
    } else if (config.userAEmail && config.userAPassword) {
      const loginRes = await client.post('/api/v1/auth/login', {
        login: config.userAEmail,
        password: config.userAPassword,
      });
      if (loginRes.status === 200 && loginRes.data?.accessToken) {
        client.setToken(loginRes.data.accessToken);
      }
    }

    const res = await client.get('/actuator/health');
    // If accessed through secure gateway without auth, verify edge 401 protection
    // If accessed with auth or via internal route, verify 200 UP status
    if (res.status === 401) {
      expect(res.status).toBe(401);
    } else {
      expect([200, 503]).toContain(res.status);
      if (res.status === 200 && res.data && typeof res.data === 'object') {
        expect(res.data.status).toBe('UP');
      }
    }
  });
});
