import http from 'k6/http';
import { check, sleep } from 'k6';
import { textSummary } from 'https://jslib.k6.io/k6-summary/0.0.2/index.js';
import {
  getTargetConfig,
  discoverOrSeedShow,
  logUnexpectedResponse,
  buildVuHeaders,
  scaleVus,
} from '../lib/api-client.js';
import { generateHtmlReport } from '../lib/html-reporter.js';

http.setResponseCallback(http.expectedStatuses(200, 206));

const START_CHUNK_BYTES = 131_072; // 128 KiB
const MULTI_MB_CHUNK_BYTES = 2_097_152; // 2 MiB

export const options = {
  insecureSkipTLSVerify: true,
  scenarios: {
    large_media_load: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: '20s', target: scaleVus(10) },
        { duration: '40s', target: scaleVus(20) },
        { duration: '1m', target: scaleVus(40) },
        { duration: '40s', target: scaleVus(40) },
        { duration: '20s', target: 0 },
      ],
      gracefulRampDown: '15s',
    },
  },
  thresholds: {
    'http_req_failed{expected_failure:false}': ['rate<0.01'],
    'http_req_duration{type:start}': ['p(95)<250'],
    'http_req_duration{type:mid_seek}': ['p(95)<350'],
    'http_req_duration{type:multi_mb}': ['p(95)<1500'],
  },
};

function parseTotalBytesFromContentRange(headerValue) {
  if (!headerValue) return 0;
  const match = String(headerValue).match(/\/(\d+)$/);
  return match ? Number(match[1]) : 0;
}

export function buildByteRange(totalBytes, roll, randValue) {
  if (totalBytes <= START_CHUNK_BYTES || roll < 0.45) {
    const end = Math.max(0, Math.min(START_CHUNK_BYTES - 1, totalBytes - 1));
    return { type: 'start', start: 0, end };
  }
  if (roll < 0.85) {
    const maxStart = Math.max(0, totalBytes - START_CHUNK_BYTES);
    const start = Math.floor(randValue * maxStart);
    return { type: 'mid_seek', start, end: start + START_CHUNK_BYTES - 1 };
  }
  const chunkLen = Math.min(MULTI_MB_CHUNK_BYTES, totalBytes);
  const maxStart = Math.max(0, totalBytes - chunkLen);
  const start = Math.floor(randValue * maxStart);
  return { type: 'multi_mb', start, end: start + chunkLen - 1 };
}

export function setup() {
  const config = getTargetConfig();
  const showData = discoverOrSeedShow(config);
  let totalBytes = 0;

  const probeRes = http.get(showData.streamUrl, {
    headers: Object.assign({}, config.headers, { Range: 'bytes=0-0' }),
    tags: { type: 'setup_probe', expected_failure: 'false' },
  });
  const cr = probeRes.headers['Content-Range'] || probeRes.headers['content-range'] || '';
  totalBytes = parseTotalBytesFromContentRange(cr);
  if (!totalBytes) {
    const cl = Number(probeRes.headers['Content-Length'] || probeRes.headers['content-length'] || 0);
    totalBytes = cl || START_CHUNK_BYTES;
  }
  console.log(
    `[k6 large-media] streamUrl=${showData.streamUrl} totalBytes=${totalBytes}`
  );
  return { config, showData, totalBytes };
}

export default function (data) {
  const { config, showData, totalBytes } = data;
  const reqHeaders = buildVuHeaders(config.headers);
  const spec = buildByteRange(totalBytes, Math.random(), Math.random());
  const rangeHeader = `bytes=${spec.start}-${spec.end}`;

  const res = http.get(showData.streamUrl, {
    headers: Object.assign({}, reqHeaders, { Range: rangeHeader }),
    tags: { type: spec.type, expected_failure: 'false' },
  });

  const expectedLen = spec.end - spec.start + 1;
  check(res, {
    'Large media returns 200 or 206': (r) => r.status === 200 || r.status === 206,
    'Large media returns non-empty payload': (r) => {
      const rawCl = r.headers['Content-Length'] ?? r.headers['content-length'];
      if (rawCl !== undefined && rawCl !== '') {
        return Number(rawCl) > 0;
      }
      if (typeof r.body === 'string') {
        return r.body.length > 0;
      }
      if (r.body && r.body.byteLength !== undefined) {
        return r.body.byteLength > 0;
      }
      return false;
    },
    'Large media Content-Range matches when 206': (r) => {
      if (r.status !== 206) return true;
      const cr = r.headers['Content-Range'] || r.headers['content-range'] || '';
      return cr.startsWith(`bytes ${spec.start}-${spec.end}/`);
    },
    'Large media chunk length matches when Content-Length present': (r) => {
      const rawCl = r.headers['Content-Length'] ?? r.headers['content-length'];
      if (rawCl === undefined || rawCl === '') return true;
      return Number(rawCl) === expectedLen;
    },
  });
  logUnexpectedResponse(res, `large-media-${spec.type}`, [200, 206]);

  sleep(0.2 + Math.random() * 0.4);
}

export function handleSummary(data) {
  return {
    stdout: textSummary(data, { indent: ' ', enableColors: true }),
    'reports/k6-report.html': generateHtmlReport(
      data,
      'Harborline Platform — Large Media (~150 MiB) Load Test'
    ),
    'reports/k6-metrics.json': JSON.stringify(data, null, 2),
  };
}
