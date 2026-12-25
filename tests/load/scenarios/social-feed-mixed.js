import http from 'k6/http';
import { check, sleep } from 'k6';
import { textSummary } from 'https://jslib.k6.io/k6-summary/0.0.2/index.js';
import { getTargetConfig, ensureAuthConfig, logUnexpectedResponse, scaleVus } from '../lib/api-client.js';
import { generateHtmlReport } from '../lib/html-reporter.js';

// Treat 200, 201, 204, and 429 (expected edge write/read rate-limiting under burst) as valid non-5xx responses
http.setResponseCallback(http.expectedStatuses(200, 201, 204, 429));

export const options = {
  insecureSkipTLSVerify: true,
  scenarios: {
    social_feed_mixed_load: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: '20s', target: scaleVus(25) },
        { duration: '40s', target: scaleVus(100) },
        { duration: '1m', target: scaleVus(100) },
        { duration: '15s', target: 0 },
      ],
      gracefulRampDown: '10s',
    },
  },
  thresholds: {
    'http_req_failed{expected_failure:false}': ['rate<0.01'],
    'http_req_duration{type:feed_read}': ['p(95)<500'],
    'http_req_duration{type:profile_read}': ['p(95)<400'],
  },
};

export function setup() {
  const config = ensureAuthConfig(getTargetConfig());
  let authorId = null;

  if (config.hasAuth) {
    const profRes = http.get(`${config.baseUrl}/api/v1/profiles/me`, {
      headers: config.headers,
      tags: { type: 'profile_read', expected_failure: 'false' },
    });
    if (profRes.status === 200) {
      try {
        authorId = JSON.parse(profRes.body).id || null;
      } catch (_) {
        authorId = null;
      }
    }
  }

  return { config, authorId };
}

export default function (data) {
  const { config, authorId } = data;
  const { baseUrl, headers, hasAuth } = config;

  if (!hasAuth) {
    const healthRes = http.get(`${baseUrl}/health`, {
      headers,
      tags: { type: 'feed_read', expected_failure: 'false' },
    });
    check(healthRes, {
      'Gateway health returns 200': (r) => r.status === 200,
    });
    sleep(0.3);
    return;
  }

  const roll = Math.random();

  if (roll < 0.6) {
    // 60%: Personal Timeline Read (BFF -> Feeds Valkey/Kvrocks -> Posts -> Profiles)
    const feedRes = http.get(`${baseUrl}/api/v1/feeds/me?limit=20`, {
      headers,
      tags: { type: 'feed_read', expected_failure: 'false' },
    });
    check(feedRes, {
      'Feed read returns 200 or 429 without 5xx': (r) => r.status === 200 || r.status === 429,
    });
    logUnexpectedResponse(feedRes, 'social-feed-read', [200, 429]);
  } else if (roll < 0.9) {
    // 30%: Profile Read (BFF -> Profiles)
    const profRes = http.get(`${baseUrl}/api/v1/profiles/me`, {
      headers,
      tags: { type: 'profile_read', expected_failure: 'false' },
    });
    check(profRes, {
      'Profile read returns 200 or 429 without 5xx': (r) => r.status === 200 || r.status === 429,
    });
    logUnexpectedResponse(profRes, 'social-profile-read', [200, 429]);
  } else if (authorId) {
    // 10%: Post Creation Write (BFF -> Posts -> Chronicle Outbox -> Valkey Stream -> Feeds)
    const payload = JSON.stringify({
      authorId,
      postType: 'TEXT',
      content: {
        text: `k6 social load post vu=${__VU} iter=${__ITER}`,
        hashtags: ['k6socialload'],
        mentions: [],
      },
      publishedAt: new Date().toISOString(),
    });
    const postHeaders = Object.assign({}, headers, { 'Content-Type': 'application/json' });
    const postRes = http.post(`${baseUrl}/api/v1/posts`, payload, {
      headers: postHeaders,
      tags: { type: 'social_write', expected_failure: 'false' },
    });
    check(postRes, {
      'Post write returns 200/201 or 429 throttle without 5xx': (r) =>
        r.status === 200 || r.status === 201 || r.status === 429,
    });
    logUnexpectedResponse(postRes, 'social-post-write', [200, 201, 429]);
  }

  sleep(0.25 + Math.random() * 0.25);
}

export function handleSummary(data) {
  return {
    stdout: textSummary(data, { indent: ' ', enableColors: true }),
    'reports/k6-report.html': generateHtmlReport(
      data,
      'Harborline Platform — Social Graph & Feed Mixed Load Test'
    ),
    'reports/k6-metrics.json': JSON.stringify(data, null, 2),
  };
}
