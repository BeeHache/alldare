import http from 'k6/http';
import { check, sleep } from 'k6';
import { textSummary } from 'https://jslib.k6.io/k6-summary/0.0.2/index.js';
import { getTargetConfig, discoverOrSeedShow, logUnexpectedResponse } from '../lib/api-client.js';
import { rssThresholds } from '../lib/thresholds.js';
import { generateHtmlReport } from '../lib/html-reporter.js';

http.setResponseCallback(http.expectedStatuses(200, 404));

export const options = {
  insecureSkipTLSVerify: true,
  scenarios: {
    rss_syndication_load: {
      executor: 'constant-vus',
      vus: 100,
      duration: '2m',
    },
  },
  thresholds: rssThresholds,
};

export function setup() {
  const config = getTargetConfig();
  const showData = discoverOrSeedShow(config);
  return { config, showData };
}

export default function (data) {
  const { config, showData } = data;
  const { headers } = config;

  const res = http.get(showData.rssUrl, {
    headers,
    tags: { type: 'metadata', expected_failure: 'false' },
  });

  check(res, {
    'Status is 200 or 404': (r) => r.status === 200 || r.status === 404,
    'No 5xx server error': (r) => r.status < 500,
  });
  logUnexpectedResponse(res, 'rss-syndication', [200, 404]);

  sleep(0.1 + Math.random() * 0.2);
}

export function handleSummary(data) {
  return {
    'stdout': textSummary(data, { indent: ' ', enableColors: true }),
    'reports/k6-report.html': generateHtmlReport(data, 'Alldare Platform — RSS Syndication Load Test'),
    'reports/k6-metrics.json': JSON.stringify(data, null, 2),
  };
}
