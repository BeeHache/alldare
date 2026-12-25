import { execFileSync } from 'node:child_process';
import { describe, it, expect, beforeAll } from 'vitest';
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
const isCloudStagingTarget = config.baseUrl.includes('staging.harborline.social');
const coreDroplet = isCloudStagingTarget ? resolveStagingDroplet('harborline-staging') : null;
const adminDroplet = isCloudStagingTarget ? resolveStagingDroplet('harborline-admin-staging') : null;

const CORE_METRICS_ENDPOINTS = [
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

describe.skipIf(!coreDroplet)(
  'Suite 10: Full-Mesh Prometheus Observability & DigitalOcean Metrics Agent',
  () => {
    let coreAgentState = '';
    let metricsStatusMap: Record<string, string> = {};
    let adminAgentState = '';
    let prometheusTargetsPayload = '{}';

    beforeAll(() => {
      // Execute all host/VPC observability checks in a single SSH connection so UFW SSH rate-limiting is never triggered
      const metricsChecks = CORE_METRICS_ENDPOINTS.map(
        (svc) =>
          `code=$(docker exec harborline-gateway-staging curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:9100/metrics/${svc}); echo "METRIC_${svc}=$code"`
      ).join('; ');

      const adminChecks = adminDroplet
        ? [
            `ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=8 root@${adminDroplet.privateIp} '`,
            `agent_state="inactive"; targets="{}";`,
            // Wait up to 90s for do-agent and slower Spring Boot targets (e.g. harborline-admin ~62s boot) after fresh spin-up
            `for attempt in $(seq 1 18); do`,
            `agent_state=$(systemctl is-active do-agent || true);`,
            `targets=$(docker exec harborline-prometheus-staging wget -qO- http://127.0.0.1:9090/api/v1/targets || echo "{}");`,
            `if [ "$agent_state" = "active" ] && printf "%s" "$targets" | grep -q "\"activeTargets\"" && ! printf "%s" "$targets" | grep -q "\"health\":\"down\""; then break; fi;`,
            `[ "$attempt" -lt 18 ] && sleep 5;`,
            `done;`,
            `echo "ADMIN_DO_AGENT=$agent_state";`,
            `printf "PROM_TARGETS=%s\\n" "$targets"`,
            `'`,
          ].join(' ')
        : 'true';

      const combinedRemoteScript = [
        `echo "CORE_DO_AGENT=$(systemctl is-active do-agent)"`,
        metricsChecks,
        adminChecks,
      ].join('; ');

      const raw = execFileSync(
        'ssh',
        [
          '-A',
          '-o',
          'BatchMode=yes',
          '-o',
          'StrictHostKeyChecking=no',
          '-o',
          'UserKnownHostsFile=/dev/null',
          '-o',
          'LogLevel=ERROR',
          '-o',
          'ConnectTimeout=10',
          `root@${coreDroplet!.publicIp}`,
          combinedRemoteScript,
        ],
        { encoding: 'utf8', timeout: 115000 }
      );

      for (const line of raw.split('\n')) {
        const trimmed = line.trim();
        if (trimmed.startsWith('CORE_DO_AGENT=')) {
          coreAgentState = trimmed.slice('CORE_DO_AGENT='.length);
        } else if (trimmed.startsWith('METRIC_')) {
          const eq = trimmed.indexOf('=');
          if (eq > 0) {
            metricsStatusMap[trimmed.slice('METRIC_'.length, eq)] = trimmed.slice(eq + 1);
          }
        } else if (trimmed.startsWith('ADMIN_DO_AGENT=')) {
          adminAgentState = trimmed.slice('ADMIN_DO_AGENT='.length);
        } else if (trimmed.startsWith('PROM_TARGETS=')) {
          prometheusTargetsPayload = trimmed.slice('PROM_TARGETS='.length);
        }
      }
    }, 120000);

    it('Core staging droplet has DigitalOcean monitoring feature enabled and do-agent active', () => {
      expect(coreDroplet).not.toBeNull();
      expect(coreDroplet!.features).toContain('monitoring');
      expect(coreAgentState).toBe('active');
    });

    it('All 13 Droplet A internal Prometheus metrics proxy endpoints (:9100/metrics/*) return 200 OK', () => {
      const non200 = CORE_METRICS_ENDPOINTS.filter((svc) => metricsStatusMap[svc] !== '200').map(
        (svc) => `${svc}:${metricsStatusMap[svc] || 'missing'}`
      );
      expect(non200).toEqual([]);
    });

    it.skipIf(!adminDroplet)(
      'Admin staging droplet has do-agent active and all 16 Prometheus scrape jobs report UP',
      () => {
        expect(adminDroplet!.features).toContain('monitoring');
        expect(adminAgentState).toBe('active');

        const parsed = JSON.parse(prometheusTargetsPayload);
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
