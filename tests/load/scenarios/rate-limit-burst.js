import http from 'k6/http';
import { check } from 'k6';
import { Counter } from 'k6/metrics';
import { textSummary } from 'https://jslib.k6.io/k6-summary/0.0.2/index.js';
import { getTargetConfig } from '../lib/api-client.js';
import { burstRateLimitThresholds } from '../lib/thresholds.js';
import { generateHtmlReport } from '../lib/html-reporter.js';

http.setResponseCallback(http.expectedStatuses(200, 401, 429));

const rateLimitHits = new Counter('rate_limit_429_hits');

export const options = {
  insecureSkipTLSVerify: true,
  scenarios: {
    gateway_rate_limit_burst: {
      executor: 'constant-arrival-rate',
      rate: 300,            // 300 requests per second burst
      timeUnit: '1s',
      duration: '30s',
      preAllocatedVUs: 50,
      maxVUs: 100,
    },
  },
  thresholds: burstRateLimitThresholds,
};

export function setup() {
  return getTargetConfig();
}

export default function (config) {
  const { baseUrl, headers } = config;

  const res = http.get(`${baseUrl}/api/v1/podcasts/shows`, {
    headers,
    tags: { type: 'burst' },
  });

  if (res.status === 429) {
    rateLimitHits.add(1);
  }

  check(res, {
    'Gateway responds (200/401) or throttles with 429': (r) => r.status === 200 || r.status === 401 || r.status === 429,
    'No 5xx server errors under burst': (r) => r.status < 500,
  });
}

export function handleSummary(data) {
  return {
    'stdout': textSummary(data, { indent: ' ', enableColors: true }),
    'reports/k6-report.html': generateHtmlReport(data, 'Harborline Platform — Gateway Rate-Limit Burst Test'),
    'reports/k6-metrics.json': JSON.stringify(data, null, 2),
  };
}
