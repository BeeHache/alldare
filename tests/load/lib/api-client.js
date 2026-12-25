import http from 'k6/http';
import { sleep } from 'k6';

let SAMPLE_MP3_BYTES = null;
try {
  SAMPLE_MP3_BYTES = open('../fixtures/sample.mp3', 'b');
} catch (_) {
  SAMPLE_MP3_BYTES = null;
}

const MAX_LOGGED_FAILURES_PER_VU = 10;
let loggedFailuresInVu = 0;

/**
 * Logs unexpected HTTP responses (capped per VU) so exact status codes,
 * transport errors, and upstream error snippets are preserved in k6 output.
 */
export function logUnexpectedResponse(res, label, allowedStatuses = [200]) {
  if (!res) return;
  const status = res.status;
  if (allowedStatuses.includes(status) && status !== 0) {
    return;
  }
  if (loggedFailuresInVu >= MAX_LOGGED_FAILURES_PER_VU) {
    return;
  }
  loggedFailuresInVu += 1;
  const rawBody = typeof res.body === 'string' ? res.body.replace(/\s+/g, ' ').slice(0, 200) : '';
  const errDetail = res.error ? ` error="${res.error}"` : '';
  const url = res.url || '';
  console.warn(
    `[k6 failure #${loggedFailuresInVu} vu=${__VU}] ${label} status=${status}${errDetail} url=${url} body="${rawBody}"`
  );
}

function normalizeBearerToken(rawToken) {
  if (!rawToken) {
    return '';
  }
  const trimmed = String(rawToken).trim();
  if (
    !trimmed ||
    trimmed.toLowerCase() === 'null' ||
    trimmed.toLowerCase() === 'undefined' ||
    trimmed.length < 50
  ) {
    return '';
  }
  return trimmed;
}

export function buildVuHeaders(baseHeaders) {
  if (__ENV.SIMULATE_DISTINCT_LISTENERS !== 'true') {
    return baseHeaders;
  }
  const region = __ENV.GENERATOR_REGION || 'local';
  return Object.assign({}, baseHeaders, {
    'User-Agent': `Harborline-k6-VU-${region}-${__VU}/1.0`,
  });
}

export function scaleVus(baseVus) {
  const factor = Number(__ENV.VU_SCALE || '1');
  if (!Number.isFinite(factor) || factor <= 0) {
    return baseVus;
  }
  return Math.max(1, Math.round(baseVus * factor));
}

export function getTargetConfig() {
  const targetUrl = (__ENV.TARGET_URL || 'http://localhost:8080').replace(/\/$/, '');
  const hostHeader = __ENV.TARGET_HOST_HEADER || '';
  const apiUrl = (__ENV.API_URL || targetUrl).replace(/\/$/, '');
  const apiHostHeader = __ENV.API_HOST_HEADER || hostHeader;
  const bearerToken = normalizeBearerToken(__ENV.AUTH_BEARER_TOKEN || '');

  // Public headers: NEVER attach Authorization so public /podcasts/* routes remain anonymous
  const headers = {
    Accept: 'application/json, audio/mpeg, application/rss+xml, application/xml',
    'User-Agent': 'Harborline-k6-LoadTest/1.0',
  };

  if (hostHeader) {
    headers['Host'] = hostHeader;
  }

  const authHeaders = Object.assign({}, headers);
  if (bearerToken) {
    authHeaders['Authorization'] = `Bearer ${bearerToken}`;
  }

  return {
    baseUrl: targetUrl,
    apiUrl,
    apiHostHeader,
    headers,
    authHeaders,
    bearerToken,
    hasAuth: Boolean(bearerToken),
  };
}

function resolveOidcTarget(baseUrl, defaultHostHeader, location) {
  const match = location.match(/^https?:\/\/([^/]+)(\/.*)$/);
  if (match) {
    return {
      url: `${baseUrl}${match[2]}`,
      host: defaultHostHeader || match[1],
    };
  }
  return {
    url: `${baseUrl}${location.startsWith('/') ? '' : '/'}${location}`,
    host: defaultHostHeader || '',
  };
}

function getHeaderCaseInsensitive(headers, name) {
  if (!headers) return '';
  const target = name.toLowerCase();
  for (const key of Object.keys(headers)) {
    if (key.toLowerCase() === target) {
      const val = headers[key];
      return Array.isArray(val) ? val[0] : val;
    }
  }
  return '';
}

function loginWithMockOidc(config, baseHeaders, login) {
  const startHeaders = Object.assign({}, baseHeaders);
  delete startHeaders['Content-Type'];

  const startRes = http.get(`${config.apiUrl}/oauth2/authorization/google`, {
    headers: startHeaders,
    redirects: 0,
    tags: { type: 'auth_setup', expected_failure: 'false' },
  });

  const authorizeLocation = getHeaderCaseInsensitive(startRes.headers, 'location');
  if (startRes.status < 300 || startRes.status >= 400 || !authorizeLocation || !authorizeLocation.includes('mock-oauth2')) {
    console.warn(
      `[k6 auth] OIDC start failed: status=${startRes.status} location="${authorizeLocation}" url=${config.apiUrl}/oauth2/authorization/google`
    );
    return '';
  }

  const isExternalMockHost =
    /^https?:\/\//i.test(authorizeLocation) && !authorizeLocation.startsWith(config.apiUrl);
  const authorizeTarget = isExternalMockHost
    ? { url: authorizeLocation, host: '' }
    : resolveOidcTarget(config.apiUrl, config.apiHostHeader, authorizeLocation);
  const formHeaders = Object.assign({}, startHeaders, {
    'Content-Type': 'application/x-www-form-urlencoded',
  });
  if (authorizeTarget.host) {
    formHeaders['Host'] = authorizeTarget.host;
  } else {
    delete formHeaders['Host'];
    delete formHeaders['Accept'];
  }

  const claims = JSON.stringify({
    email: `${login}@staging.harborline.social`,
    name: login,
    email_verified: true,
  });
  const formBody = `username=${encodeURIComponent(login)}&claims=${encodeURIComponent(claims)}`;

  const mockAuthRes = http.post(
    authorizeTarget.url,
    formBody,
    {
      headers: formHeaders,
      redirects: 0,
      tags: { type: 'auth_setup', expected_failure: 'false' },
    }
  );

  const callbackLocation = getHeaderCaseInsensitive(mockAuthRes.headers, 'location');
  if (mockAuthRes.status < 300 || mockAuthRes.status >= 400 || !callbackLocation) {
    console.warn(
      `[k6 auth] mock-oauth2 login failed: status=${mockAuthRes.status} location="${callbackLocation}" url=${authorizeTarget.url}`
    );
    return '';
  }

  const callbackTarget = resolveOidcTarget(config.apiUrl, config.apiHostHeader, callbackLocation);
  const callbackHeaders = Object.assign({}, startHeaders);
  if (callbackTarget.host) {
    callbackHeaders['Host'] = callbackTarget.host;
  }

  const callbackRes = http.get(callbackTarget.url, {
    headers: callbackHeaders,
    redirects: 0,
    tags: { type: 'auth_setup', expected_failure: 'false' },
  });

  const finalLocation = getHeaderCaseInsensitive(callbackRes.headers, 'location');
  if (finalLocation) {
    const tokenMatch = finalLocation.match(/[?&]token=([^&]+)/);
    if (tokenMatch && tokenMatch[1]) {
      return decodeURIComponent(tokenMatch[1]);
    }
  }

  const cookieToken = callbackRes.cookies && callbackRes.cookies.harborline_auth_token && callbackRes.cookies.harborline_auth_token[0];
  if (cookieToken && cookieToken.value) {
    return cookieToken.value;
  }

  console.warn(
    `[k6 auth] OIDC callback returned no token: status=${callbackRes.status} location="${finalLocation}" url=${callbackTarget.url}`
  );
  return '';
}

/**
 * Ensures a valid 15-minute JWT is present on config using mock-oauth2 Social OIDC
 * (or AUTH_BEARER_TOKEN when provided). Public users never authenticate via password.
 */
export function ensureAuthConfig(config) {
  if (config.hasAuth && config.bearerToken) {
    return Object.assign({}, config, {
      headers: Object.assign({}, config.headers, {
        Authorization: `Bearer ${config.bearerToken}`,
      }),
    });
  }

  const apiHeaders = {
    Accept: 'application/json',
    'User-Agent': 'Harborline-k6-LoadTest/1.0',
  };
  if (config.apiHostHeader) {
    apiHeaders['Host'] = config.apiHostHeader;
  }

  const stamp = `${Date.now().toString(36)}${Math.floor(Math.random() * 1000)}`;
  const login = `k6_bench_${stamp}`;

  const oidcToken = loginWithMockOidc(config, apiHeaders, login);
  if (oidcToken) {
    return Object.assign({}, config, {
      headers: Object.assign({}, config.headers, {
        Authorization: `Bearer ${oidcToken}`,
      }),
      bearerToken: oidcToken,
      hasAuth: true,
    });
  }

  console.warn('[k6 auth] Social OIDC login did not yield a token; continuing unauthenticated.');
  return config;
}

function buildApiHeaders(authConfig, extra = {}) {
  const h = Object.assign(
    {
      Accept: 'application/json',
      'User-Agent': 'Harborline-k6-LoadTest/1.0',
    },
    extra
  );
  if (authConfig.apiHostHeader) {
    h['Host'] = authConfig.apiHostHeader;
  }
  if (authConfig.headers && authConfig.headers['Authorization']) {
    h['Authorization'] = authConfig.headers['Authorization'];
  }
  return h;
}

function isStreamReachable(baseUrl, headers, episodeId) {
  const probeHeaders = Object.assign({}, headers, { Range: 'bytes=0-1023' });
  delete probeHeaders['Authorization'];
  const res = http.get(`${baseUrl}/podcasts/stream/${episodeId}.mp3`, {
    headers: probeHeaders,
    tags: { type: 'setup_probe', expected_failure: 'false' },
  });
  return res.status === 206 || res.status === 200;
}

function requestWithRetry(requestFn, label, maxAttempts = 3, delaySeconds = 2) {
  let lastRes = null;
  for (let attempt = 1; attempt <= maxAttempts; attempt += 1) {
    lastRes = requestFn();
    if (lastRes && lastRes.status >= 200 && lastRes.status < 500 && lastRes.status !== 0) {
      return lastRes;
    }
    const status = lastRes ? lastRes.status : 0;
    console.warn(`[k6 setup] ${label} attempt ${attempt}/${maxAttempts} failed (status=${status}); retrying in ${delaySeconds}s...`);
    if (attempt < maxAttempts) {
      sleep(delaySeconds);
    }
  }
  return lastRes;
}

/**
 * Discovers an existing live-streamable show/episode or automatically seeds one via the BFF API.
 * Retries transient cold-start 5xx/timeouts and fails fast instead of benchmarking a 404 fallback.
 */
export function discoverOrSeedShow(config) {
  const { baseUrl } = config;

  // 1. Explicit environment override
  if (__ENV.PODCAST_SHOW_SLUG && __ENV.PODCAST_EPISODE_ID) {
    return {
      showId: __ENV.PODCAST_SHOW_ID || '11111111-1111-1111-1111-111111111111',
      showSlug: __ENV.PODCAST_SHOW_SLUG,
      episodeId: __ENV.PODCAST_EPISODE_ID,
      rssUrl: `${baseUrl}/podcasts/shows/${__ENV.PODCAST_SHOW_SLUG}/rss.xml`,
      streamUrl: `${baseUrl}/podcasts/stream/${__ENV.PODCAST_EPISODE_ID}.mp3`,
    };
  }

  const authConfig = ensureAuthConfig(config);
  if (!authConfig.hasAuth) {
    throw new Error('[k6 setup] Social OIDC auth failed and no AUTH_BEARER_TOKEN or PODCAST_EPISODE_ID was provided.');
  }

  const apiHeaders = buildApiHeaders(authConfig);
  const listRes = requestWithRetry(
    () =>
      http.get(`${authConfig.apiUrl}/api/v1/podcasts/shows`, {
        headers: apiHeaders,
        tags: { type: 'setup_probe', expected_failure: 'false' },
      }),
    'GET /api/v1/podcasts/shows'
  );

  if (listRes && listRes.status === 200) {
    try {
      const data = JSON.parse(listRes.body);
      const items = Array.isArray(data) ? data : data.content || [];
      for (const candidate of items) {
        if (!candidate.slug) continue;
        const episodesRes = http.get(
          `${authConfig.apiUrl}/api/v1/podcasts/shows/${candidate.id}/episodes`,
          { headers: apiHeaders, tags: { type: 'setup_probe', expected_failure: 'false' } }
        );
        if (episodesRes.status !== 200) continue;
        const epData = JSON.parse(episodesRes.body);
        const episodes = Array.isArray(epData) ? epData : epData.content || [];
        const publishedEp = episodes.find((e) => !e.isDraft) || episodes[0];
        if (publishedEp && isStreamReachable(baseUrl, config.headers, publishedEp.id)) {
          return {
            showId: candidate.id,
            showSlug: candidate.slug,
            episodeId: publishedEp.id,
            rssUrl: `${baseUrl}/podcasts/shows/${candidate.slug}/rss.xml`,
            streamUrl: `${baseUrl}/podcasts/stream/${publishedEp.id}.mp3`,
          };
        }
      }
    } catch (_) {
      // Proceed to auto-seed
    }
  }

  // 3. Auto-seed a public show + published episode backed by live Spaces audio
  const stamp = `${Date.now().toString(36)}`;
  const slug = `k6-auto-${stamp}`;
  let mediaUrl =
    __ENV.PODCAST_BENCHMARK_MEDIA_URL ||
    'https://harborline-media-staging.nyc3.digitaloceanspaces.com/public/load-benchmark.mp3';

  // Ensure the seeded MP3 is large enough (default 2 MiB) so Range: bytes=0-131071 returns full 128 KiB chunks
  const targetBytes = Number(__ENV.PODCAST_BENCHMARK_MIN_BYTES || 2 * 1024 * 1024);
  let uploadBytes = SAMPLE_MP3_BYTES;
  if (SAMPLE_MP3_BYTES && SAMPLE_MP3_BYTES.byteLength > 0 && SAMPLE_MP3_BYTES.byteLength < targetBytes) {
    const src = new Uint8Array(SAMPLE_MP3_BYTES);
    const padded = new Uint8Array(targetBytes);
    for (let offset = 0; offset < targetBytes; offset += src.length) {
      padded.set(src.subarray(0, Math.min(src.length, targetBytes - offset)), offset);
    }
    uploadBytes = padded.buffer;
  }
  let fileSizeBytes = uploadBytes ? uploadBytes.byteLength : targetBytes;

  if (uploadBytes && !__ENV.PODCAST_BENCHMARK_MEDIA_URL) {
    const presignRes = requestWithRetry(
      () =>
        http.get(`${authConfig.apiUrl}/api/v1/storage/presigned-url?contentType=audio/mpeg`, {
          headers: apiHeaders,
          tags: { type: 'setup_seed', expected_failure: 'false' },
        }),
      'GET /api/v1/storage/presigned-url'
    );
    if (presignRes && presignRes.status === 200) {
      try {
        const presign = JSON.parse(presignRes.body);
        if (presign.uploadUrl) {
          const putRes = http.put(presign.uploadUrl, uploadBytes, {
            headers: { 'Content-Type': 'audio/mpeg' },
            tags: { type: 'setup_seed', expected_failure: 'false' },
          });
          if ((putRes.status === 200 || putRes.status === 204) && presign.fileName) {
            const cleanUrl = presign.uploadUrl.split('?')[0];
            const headProbe = http.head(cleanUrl);
            if (headProbe.status === 200) {
              mediaUrl = cleanUrl;
            }
          }
        }
      } catch (_) {
        // Keep default benchmark media URL
      }
    }
  }

  const jsonHeaders = buildApiHeaders(authConfig, { 'Content-Type': 'application/json' });
  const showRes = requestWithRetry(
    () =>
      http.post(
        `${authConfig.apiUrl}/api/v1/podcasts/shows`,
        JSON.stringify({
          title: `k6 Benchmark Show ${stamp}`,
          slug,
          description: 'Automated k6 load benchmark show',
          category: 'Technology',
          authorName: 'Harborline Benchmark',
          email: 'benchmark@harborline.social',
          isPublic: true,
          showType: 'AUDIO',
        }),
        { headers: jsonHeaders, tags: { type: 'setup_seed', expected_failure: 'false' } }
      ),
    'POST /api/v1/podcasts/shows'
  );

  if (!showRes || (showRes.status !== 201 && showRes.status !== 200)) {
    throw new Error(
      `[k6 setup] Failed to create benchmark show (status=${showRes ? showRes.status : 0}): ${showRes ? String(showRes.body).slice(0, 200) : ''}`
    );
  }

  const createdShow = JSON.parse(showRes.body);
  const actualSlug = createdShow.slug || slug;
  const epRes = requestWithRetry(
    () =>
      http.post(
        `${authConfig.apiUrl}/api/v1/podcasts/episodes`,
        JSON.stringify({
          showId: createdShow.id,
          title: `k6 Benchmark Episode ${stamp}`,
          description: 'Automated k6 streaming fixture',
          mediaUrl,
          mediaType: 'audio/mpeg',
          durationSeconds: 60,
          fileSizeBytes,
          isDraft: false,
        }),
        { headers: jsonHeaders, tags: { type: 'setup_seed', expected_failure: 'false' } }
      ),
    'POST /api/v1/podcasts/episodes'
  );

  if (!epRes || (epRes.status !== 201 && epRes.status !== 200)) {
    throw new Error(
      `[k6 setup] Failed to create benchmark episode (status=${epRes ? epRes.status : 0}): ${epRes ? String(epRes.body).slice(0, 200) : ''}`
    );
  }

  const createdEp = JSON.parse(epRes.body);
  const pubRes = requestWithRetry(
    () =>
      http.post(
        `${authConfig.apiUrl}/api/v1/podcasts/episodes/${createdEp.id}/publish`,
        null,
        { headers: jsonHeaders, tags: { type: 'setup_seed', expected_failure: 'false' } }
      ),
    'POST /api/v1/podcasts/episodes/publish'
  );

  if (!pubRes || pubRes.status < 200 || pubRes.status >= 300) {
    throw new Error(
      `[k6 setup] Failed to publish benchmark episode ${createdEp.id} (status=${pubRes ? pubRes.status : 0})`
    );
  }

  return {
    showId: createdShow.id,
    showSlug: actualSlug,
    episodeId: createdEp.id,
    rssUrl: `${baseUrl}/podcasts/shows/${actualSlug}/rss.xml`,
    streamUrl: `${baseUrl}/podcasts/stream/${createdEp.id}.mp3`,
  };
}
