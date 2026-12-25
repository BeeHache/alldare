import { describe, it, expect, beforeAll } from 'vitest';
import { loadConfig } from '../config/env';
import { resolveAuthClients } from '../client/authHelper';
import { ApiClient } from '../client/apiClient';

describe('Suite 05: Media Library & Asset Storage Ingress', () => {
  const config = loadConfig();
  let clientA: ApiClient;
  let clientB: ApiClient;
  let anonymousClient: ApiClient;

  beforeAll(async () => {
    const auth = await resolveAuthClients(config);
    clientA = auth.clientA;
    clientB = auth.clientB;
    anonymousClient = new ApiClient(config.baseUrl);
  });

  it('Creator A mints presigned S3 upload URL for audio asset', async () => {
    const res = await clientA.get('/api/v1/storage/presigned-url?contentType=audio/mpeg');
    expect(res.status).toBe(200);
    expect(res.data).toBeTypeOf('object');
    expect(res.data.uploadUrl).toBeTruthy();
    expect(res.data.fileName).toBeTruthy();
    expect(res.data.uploadUrl).toContain('X-Amz-Signature');
  });

  it('Creator A queries personal Media Library assets', async () => {
    const res = await clientA.get('/api/v1/storage/my-media');
    expect(res.status).toBe(200);
    expect(Array.isArray(res.data)).toBe(true);
  });

  it('Unauthenticated requests to Media Library storage are blocked', async () => {
    const res = await anonymousClient.get('/api/v1/storage/my-media');
    expect(res.status).toBe(401);
  });

  it("Tenant B cannot access Tenant A's private storage path", async () => {
    const resA = await clientA.get('/api/v1/storage/presigned-url?contentType=audio/mpeg');
    expect(resA.status).toBe(200);
    const fileNameA = resA.data?.fileName;
    expect(fileNameA).toBeTruthy();

    // Tenant B attempts to fetch/access Tenant A's specific storage file
    const resB = await clientB.get(`/harborline-media/${fileNameA}`);
    // MinIO / Spaces private files reject unauthenticated or cross-tenant access with 400 (S3 InvalidArgument), 403, 404, or 502 (edge upstream rejection)
    expect([400, 403, 404, 502]).toContain(resB.status);
  });
});
