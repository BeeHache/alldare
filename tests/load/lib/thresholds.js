/**
 * Centralized Service Level Objectives (SLOs) and Performance Thresholds for k6
 */

export const standardThresholds = {
  // 95% of metadata / RSS requests must return under 250ms; 99% under 500ms
  'http_req_duration{type:metadata}': ['p(95)<250', 'p(99)<500'],

  // 95% of live chunked audio requests must return under 120ms; 99% under 250ms
  'http_req_duration{type:stream}': ['p(95)<120', 'p(99)<250'],

  // Unexpected HTTP failures must remain below 1%
  'http_req_failed{expected_failure:false}': ['rate<0.01'],
};

export const rssThresholds = {
  // 95% of RSS syndication requests must return under 250ms; 99% under 500ms
  'http_req_duration{type:metadata}': ['p(95)<250', 'p(99)<500'],

  // Unexpected HTTP failures must remain below 1%
  'http_req_failed{expected_failure:false}': ['rate<0.01'],
};

export const burstRateLimitThresholds = {
  // Verify that OpenResty rate limiting responds quickly under burst volume without 5xx
  'http_req_duration': ['p(95)<300'],
  'http_reqs': ['rate>100'],
};
