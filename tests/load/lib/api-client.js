import http from 'k6/http';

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

export function getTargetConfig() {
  const targetUrl = (__ENV.TARGET_URL || 'http://localhost:8080').replace(/\/$/, '');
  const hostHeader = __ENV.TARGET_HOST_HEADER || '';
  const apiUrl = (__ENV.API_URL || targetUrl).replace(/\/$/, '');
  const apiHostHeader = __ENV.API_HOST_HEADER || hostHeader;
  const bearerToken = normalizeBearerToken(__ENV.AUTH_BEARER_TOKEN || '');

  // Public headers: NEVER attach Authorization so public /podcasts/* routes remain anonymous
  const headers = {
    Accept: 'application/json, audio/mpeg, application/rss+xml, application/xml',
    'User-Agent': 'Alldare-k6-LoadTest/1.0',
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
  if (startRes.status < 300 || startRes.status >= 400 || !authorizeLocation || !authorizeLocation.includes('/mock-oauth2/')) {
    return '';
  }

  const authorizeTarget = resolveOidcTarget(config.apiUrl, config.apiHostHeader, authorizeLocation);
  const formHeaders = Object.assign({}, startHeaders, {
    'Content-Type': 'application/x-www-form-urlencoded',
  });
  if (authorizeTarget.host) {
    formHeaders['Host'] = authorizeTarget.host;
  }

  const claims = JSON.stringify({
    email: `${login}@staging.alldare.online`,
    name: login,
    email_verified: true,
  });

  const mockAuthRes = http.post(
    authorizeTarget.url,
    { username: login, claims },
    {
      headers: formHeaders,
      redirects: 0,
      tags: { type: 'auth_setup', expected_failure: 'false' },
    }
  );

  const callbackLocation = getHeaderCaseInsensitive(mockAuthRes.headers, 'location');
  if (mockAuthRes.status < 300 || mockAuthRes.status >= 400 || !callbackLocation) {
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

  const cookieToken = callbackRes.cookies && callbackRes.cookies.alldare_auth_token && callbackRes.cookies.alldare_auth_token[0];
  if (cookieToken && cookieToken.value) {
    return cookieToken.value;
  }

  return '';
}

/**
 * Ensures a valid 15-minute JWT is present on config (using mock-oauth2 OIDC in staging,
 * falling back to /api/v1/auth/register + /api/v1/auth/login when AUTH_BEARER_TOKEN is omitted).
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
    'Content-Type': 'application/json',
    Accept: 'application/json',
    'User-Agent': 'Alldare-k6-LoadTest/1.0',
  };
  if (config.apiHostHeader) {
    apiHeaders['Host'] = config.apiHostHeader;
  }

  const stamp = `${Date.now().toString(36)}${Math.floor(Math.random() * 1000)}`;
  const login = `k6_bench_${stamp}`;
  const password = 'K6BenchPass123!#';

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

  const regRes = http.post(
    `${config.apiUrl}/api/v1/auth/register`,
    JSON.stringify({
      login,
      password,
      email: `${login}@staging.alldare.online`,
      displayName: login,
    }),
    { headers: apiHeaders, tags: { type: 'auth_setup', expected_failure: 'false' } }
  );

  if (regRes.status === 201 || regRes.status === 200 || regRes.status === 409) {
    const loginRes = http.post(
      `${config.apiUrl}/api/v1/auth/login`,
      JSON.stringify({ login, password }),
      { headers: apiHeaders, tags: { type: 'auth_setup', expected_failure: 'false' } }
    );
    if (loginRes.status === 200) {
      try {
        const token = JSON.parse(loginRes.body).accessToken;
        if (token) {
          const updatedHeaders = Object.assign({}, config.headers, {
            Authorization: `Bearer ${token}`,
          });
          return Object.assign({}, config, {
            headers: updatedHeaders,
            bearerToken: token,
            hasAuth: true,
          });
        }
      } catch (_) {
        // Keep unauthenticated fallback
      }
    }
  }

  return config;
}

function buildApiHeaders(authConfig, extra = {}) {
  const h = Object.assign(
    {
      Accept: 'application/json',
      'User-Agent': 'Alldare-k6-LoadTest/1.0',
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

/**
 * Discovers an existing live-streamable show/episode or automatically seeds one via the BFF API.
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

  // 2. Discover an existing public show with a live 200/206 streamable episode
  if (authConfig.hasAuth) {
    const apiHeaders = buildApiHeaders(authConfig);
    const listRes = http.get(`${authConfig.apiUrl}/api/v1/podcasts/shows`, {
      headers: apiHeaders,
      tags: { type: 'metadata', expected_failure: 'false' },
    });

    if (listRes.status === 200) {
      try {
        const data = JSON.parse(listRes.body);
        const items = Array.isArray(data) ? data : data.content || [];
        for (const candidate of items) {
          if (!candidate.slug) continue;
          const episodesRes = http.get(
            `${authConfig.apiUrl}/api/v1/podcasts/shows/${candidate.id}/episodes`,
            { headers: apiHeaders, tags: { type: 'metadata', expected_failure: 'false' } }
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
      'https://alldare-media-staging.nyc3.digitaloceanspaces.com/public/load-benchmark.mp3';
    let fileSizeBytes = SAMPLE_MP3_BYTES ? SAMPLE_MP3_BYTES.byteLength : 262144;

    if (SAMPLE_MP3_BYTES && !__ENV.PODCAST_BENCHMARK_MEDIA_URL) {
      const presignRes = http.get(
        `${authConfig.apiUrl}/api/v1/storage/presigned-url?contentType=audio/mpeg`,
        { headers: apiHeaders, tags: { type: 'setup_seed', expected_failure: 'false' } }
      );
      if (presignRes.status === 200) {
        try {
          const presign = JSON.parse(presignRes.body);
          if (presign.uploadUrl) {
            const putRes = http.put(presign.uploadUrl, SAMPLE_MP3_BYTES, {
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
    const showRes = http.post(
      `${authConfig.apiUrl}/api/v1/podcasts/shows`,
      JSON.stringify({
        title: `k6 Benchmark Show ${stamp}`,
        slug,
        description: 'Automated k6 load benchmark show',
        category: 'Technology',
        authorName: 'Alldare Benchmark',
        email: 'benchmark@alldare.online',
        isPublic: true,
        showType: 'AUDIO',
      }),
      { headers: jsonHeaders, tags: { type: 'setup_seed', expected_failure: 'false' } }
    );

    if (showRes.status === 201 || showRes.status === 200) {
      try {
        const createdShow = JSON.parse(showRes.body);
        const actualSlug = createdShow.slug || slug;
        const epRes = http.post(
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
        );
        if (epRes.status === 201 || epRes.status === 200) {
          const createdEp = JSON.parse(epRes.body);
          http.post(
            `${authConfig.apiUrl}/api/v1/podcasts/episodes/${createdEp.id}/publish`,
            null,
            { headers: jsonHeaders, tags: { type: 'setup_seed', expected_failure: 'false' } }
          );
          return {
            showId: createdShow.id,
            showSlug: actualSlug,
            episodeId: createdEp.id,
            rssUrl: `${baseUrl}/podcasts/shows/${actualSlug}/rss.xml`,
            streamUrl: `${baseUrl}/podcasts/stream/${createdEp.id}.mp3`,
          };
        }
      } catch (_) {
        // Fall through to static fallback
      }
    }
  }

  const fallbackShowId = __ENV.PODCAST_SHOW_ID || '11111111-1111-1111-1111-111111111111';
  const fallbackShowSlug = __ENV.PODCAST_SHOW_SLUG || 'alldare-load-benchmark';
  const fallbackEpisodeId = __ENV.PODCAST_EPISODE_ID || '22222222-2222-2222-2222-222222222222';

  return {
    showId: fallbackShowId,
    showSlug: fallbackShowSlug,
    episodeId: fallbackEpisodeId,
    rssUrl: `${baseUrl}/podcasts/shows/${fallbackShowSlug}/rss.xml`,
    streamUrl: `${baseUrl}/podcasts/stream/${fallbackEpisodeId}.mp3`,
  };
}
