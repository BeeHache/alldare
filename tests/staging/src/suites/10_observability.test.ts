import { execFileSync } from 'node:child_process';
import { describe, it, expect } from 'vitest';
import { loadConfig } from '../config/env';

interface DropletInfo {
  id: string;
  name: string;
  publicIp: string;
  privateIp: string;
  features: string;
}

function resolveStagingDroplet(tagName: string): DropletInfo | null {
  try {
    const out = execFileSync(
      'doctl',
      [
        'compute',
        'droplet',
        'list',
        '--tag-name',
        tagName,
        '--format',
        'ID,Name,PublicIPv4,PrivateIPv4,Features',
        '--no-header',
      ],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 8000 }
    ).trim();
    if (!out) {
      return null;
    }
    const line = out.split('\n')[0].trim();
    const parts = line.split(/\s+/);
    if (parts.length < 5) {
      return null;
    }
    return {
      id: parts[0],
      name: parts[1],
      publicIp: parts[2],
      privateIp: parts[3],
      features: parts[4],
    };
  } catch {
    return null;
  }
}

const config = loadConfig();
const isCloudStagingTarget = config.baseUrl.includes('staging.alldare.online');
const coreDroplet = isCloudStagingTarget ? resolveStagingDroplet('alldare-staging') : null;
const adminDroplet = isCloudStagingTarget ? resolveStagingDroplet('alldare-admin-staging') : null;

describe.skipIf(!coreDroplet)(
  'Suite 10: Full-Mesh Prometheus Observability & DigitalOcean Metrics Agent',
  () => {
    it('Core staging droplet has DigitalOcean monitoring feature enabled and do-agent active', () => {
      expect(coreDroplet).not.toBeNull();
      expect(coreDroplet!.features).toContain('monitoring');

      const agentState = execFileSync(
        'ssh',
        [
          '-o',
          'BatchMode=yes',
          '-o',
          'StrictHostKeyChecking=accept-new',
          '-o',
          'ConnectTimeout=8',
          `root@${coreDroplet!.publicIp}`,
          'systemctl is-active do-agent',
        ],
        { encoding: 'utf8', timeout: 15000 }
      ).trim();
      expect(agentState).toBe('active');
    });

    it('All 13 Droplet A internal Prometheus metrics proxy endpoints (:9100/metrics/*) return 200 OK', () => {
      const endpoints = [
        'gateway',
        'api',
        'auth',
        'posts',
        'media',
        'feeds',
        'profiles',
        'comments',
        'statistics',
        'podcasts',
        'financial',
        'notifications',
        'ads',
      ];
      const remoteCheck = endpoints
        .map(
          (svc) =>
            `code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:9100/metrics/${svc}); echo "${svc}:$code"`
        )
        .join('; ');

      const output = execFileSync(
        'ssh',
        [
          '-o',
          'BatchMode=yes',
          '-o',
          'StrictHostKeyChecking=accept-new',
          '-o',
          'ConnectTimeout=8',
          `root@${coreDroplet!.publicIp}`,
          remoteCheck,
        ],
        { encoding: 'utf8', timeout: 25000 }
      ).trim();

      for (const svc of endpoints) {
        expect(output).toContain(`${svc}:200`);
      }
    });

    it.skipIf(!adminDroplet)(
      'Admin staging droplet has do-agent active and all 16 Prometheus scrape jobs report UP',
      () => {
        expect(adminDroplet!.features).toContain('monitoring');

        const remoteScript = [
          `ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=8 root@${adminDroplet!.privateIp} '`,
          `echo "DO_AGENT=$(systemctl is-active do-agent)";`,
          `docker exec alldare-prometheus-staging wget -qO- http://127.0.0.1:9090/api/v1/targets`,
          `'`,
        ].join(' ');

        const raw = execFileSync(
          'ssh',
          [
            '-A',
            '-o',
            'BatchMode=yes',
            '-o',
            'StrictHostKeyChecking=accept-new',
            '-o',
            'ConnectTimeout=8',
            `root@${coreDroplet!.publicIp}`,
            remoteScript,
          ],
          { encoding: 'utf8', timeout: 25000 }
        ).trim();

        const newlineIdx = raw.indexOf('\n');
        const agentHeader = newlineIdx >= 0 ? raw.slice(0, newlineIdx).trim() : raw;
        const jsonPayload = newlineIdx >= 0 ? raw.slice(newlineIdx + 1).trim() : '{}';

        expect(agentHeader).toBe('DO_AGENT=active');

        const parsed = JSON.parse(jsonPayload);
        expect(parsed.status).toBe('success');
        const activeTargets: Array<{ labels?: { job?: string }; health?: string }> =
          parsed.data?.activeTargets || [];
        expect(activeTargets.length).toBeGreaterThanOrEqual(16);

        const downTargets = activeTargets
          .filter((t) => t.health !== 'up')
          .map((t) => `${t.labels?.job}:${t.health}`);
        expect(downTargets).toEqual([]);
      }
    );
  }
);
