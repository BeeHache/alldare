import http from 'k6/http';
import { check, sleep } from 'k6';
import { textSummary } from 'https://jslib.k6.io/k6-summary/0.0.2/index.js';
import { getTargetConfig, discoverOrSeedShow, logUnexpectedResponse } from '../lib/api-client.js';
import { standardThresholds } from '../lib/thresholds.js';
import { generateHtmlReport } from '../lib/html-reporter.js';

// Treat 200, 206 (Range Partial Content), and 404 (unseeded fixture slug/episode) as valid non-5xx responses
http.setResponseCallback(http.expectedStatuses(200, 206, 404));

export const options = {
  insecureSkipTLSVerify: true,
  scenarios: {
    stepped_streaming_load: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: '30s', target: 50 },  // Warm-up to 50 VUs
        { duration: '1m', target: 250 },  // Ramp to 250 VUs
        { duration: '2m', target: 250 },  // Sustain 250 VUs
        { duration: '1m', target: 500 },  // Spike to 500 VUs
        { duration: '2m', target: 500 },  // Sustain 500 VUs
        { duration: '30s', target: 0 },   // Cool-down
      ],
      gracefulRampDown: '15s',
    },
  },
  thresholds: standardThresholds,
};

export function setup() {
  const config = getTargetConfig();
  console.log(`[k6 setup] Target base URL: ${config.baseUrl}`);
  const showData = discoverOrSeedShow(config);
  console.log(`[k6 setup] Using Show Slug: ${showData.showSlug} (${showData.showId}), Episode ID: ${showData.episodeId}`);
  return { config, showData };
}

export default function (data) {
  const { config, showData } = data;
  const { headers } = config;

  // 1. Fetch Show Metadata / RSS Feed (40% weight)
  if (Math.random() < 0.4) {
    const rssRes = http.get(showData.rssUrl, {
      headers,
      tags: { type: 'metadata', expected_failure: 'false' },
    });

    check(rssRes, {
      'RSS feed status is 200 or 404': (r) => r.status === 200 || r.status === 404,
      'RSS response has no 5xx error': (r) => r.status < 500,
    });
    logUnexpectedResponse(rssRes, 'rss-feed', [200, 404]);
  }

  // 2. Stream Audio Chunk (Strategy B Live Chunked MP3 Streaming via /podcasts/stream/{id}.mp3) (60% weight)
  if (showData.streamUrl) {
    const streamHeaders = Object.assign({}, headers, {
      'Range': 'bytes=0-131071', // Request initial 128KB chunk
    });

    const streamRes = http.get(showData.streamUrl, {
      headers: streamHeaders,
      tags: { type: 'stream', expected_failure: 'false' },
    });

    check(streamRes, {
      'Stream status is 200, 206, or 404': (r) => r.status === 200 || r.status === 206 || r.status === 404,
      'Stream returns audio content-type on hit': (r) => {
        const ct = r.headers['Content-Type'] || r.headers['content-type'] || '';
        return r.status === 404 || ct.includes('audio') || ct.includes('octet-stream');
      },
    });
    logUnexpectedResponse(streamRes, 'podcast-stream', [200, 206, 404]);
  }

  // User pacing / think-time (200ms - 500ms)
  sleep(0.2 + Math.random() * 0.3);
}

export function handleSummary(data) {
  return {
    'stdout': textSummary(data, { indent: ' ', enableColors: true }),
    'reports/k6-report.html': generateHtmlReport(data, 'Alldare Platform — Stepped Streaming Load Test'),
    'reports/k6-metrics.json': JSON.stringify(data, null, 2),
  };
}
