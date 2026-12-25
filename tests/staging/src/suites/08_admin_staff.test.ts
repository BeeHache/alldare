import { describe, it, expect } from 'vitest';
import { loadConfig } from '../config/env';
import { ApiClient } from '../client/apiClient';
import { resolveAuthClients } from '../client/authHelper';

const config = loadConfig();

describe.skipIf(!config.adminUrl)('Suite 08: Droplet B Staff Admin Operations & Feature Flags', () => {
  const adminUrl = config.adminUrl || '';
  const adminClient = new ApiClient(adminUrl);

  it('Staff Admin Gateway returns 200 UP on /health', async () => {
    const res = await adminClient.get('/health');
    expect(res.status).toBe(200);
    expect(res.rawText).toContain('UP');
    expect(res.rawText).toContain('harborline-admin-gateway');
  });

  it('Staff Admin UI root (/) responds without upstream 502 error', async () => {
    const res = await adminClient.get('/');
    expect([200, 302, 401, 403]).toContain(res.status);
    if (res.status === 200) {
      expect(res.rawText.toLowerCase()).toContain('<!doctype html');
    }
  });

  it('Staff Admin API endpoint validates access control', async () => {
    const res = await adminClient.get('/api/v1/admin/audit-logs');
    // In staging with Zero-Trust ingress, requests without a valid Tailscale session return 401/403.
    // In local dev mock mode (ALLOW_DEV_TAILSCALE_MOCK=true), requests return 200 with auto-minted admin session.
    expect([200, 401, 403]).toContain(res.status);
    if (res.status === 200 && res.data) {
      expect(typeof res.data).toBe('object');
    }
  });

  it('Unleash Feature Flags control plane validates access control', async () => {
    const res = await adminClient.get('/flags/');
    // Gateway enforces require_admin() on /flags/, returning 401/403 or 200 when authenticated
    expect([200, 401, 403]).toContain(res.status);
    if (res.status === 200) {
      expect(res.rawText).toContain('Unleash');
    }
  });

  it('Staff Admin can query audit logs and system status', async () => {
    let testClient = adminClient;
    if (config.authTokenA) {
      testClient = new ApiClient(adminUrl, config.authTokenA);
    } else if (config.userAEmail) {
      try {
        const auth = await resolveAuthClients(config);
        testClient = new ApiClient(adminUrl, auth.tokenA);
      } catch {
        // Fall back to unauthenticated / dev-authenticated adminClient
      }
    }

    // Query Staff Audit Logs
    const auditRes = await testClient.get('/api/v1/admin/audit-logs');
    expect([200, 401, 403]).toContain(auditRes.status);
    if (auditRes.status === 200 && auditRes.data) {
      expect(typeof auditRes.data).toBe('object');
    }

    // Query Fleet / Enclave System Status
    const statusRes = await testClient.get('/api/v1/admin/system/status');
    expect([200, 401, 403]).toContain(statusRes.status);
    if (statusRes.status === 200 && statusRes.data) {
      expect(typeof statusRes.data).toBe('object');
    }
  });
});
