import http from 'k6/http';

export function getTargetConfig() {
  const targetUrl = __ENV.TARGET_URL || 'http://localhost:8080';
  const hostHeader = __ENV.TARGET_HOST_HEADER || '';

  const headers = {
    'Accept': 'application/json, audio/mpeg, application/rss+xml',
    'User-Agent': 'Alldare-k6-LoadTest/1.0',
  };

  if (hostHeader) {
    headers['Host'] = hostHeader;
  }

  return {
    baseUrl: targetUrl.replace(/\/$/, ''),
    headers,
  };
}

/**
 * Discovers or seeds a test podcast show and episode for the load run
 */
export function discoverOrSeedShow(config) {
  const { baseUrl, headers } = config;

  // Try discovery first
  const listRes = http.get(`${baseUrl}/api/v1/podcasts?size=5`, {
    headers,
    tags: { type: 'metadata' },
  });

  if (listRes.status === 200) {
    try {
      const data = JSON.parse(listRes.body);
      const items = Array.isArray(data) ? data : (data.content || []);
      if (items.length > 0) {
        const show = items[0];
        const episodesRes = http.get(`${baseUrl}/api/v1/podcasts/${show.id}/episodes?size=5`, {
          headers,
          tags: { type: 'metadata' },
        });
        if (episodesRes.status === 200) {
          const epData = JSON.parse(episodesRes.body);
          const episodes = Array.isArray(epData) ? epData : (epData.content || []);
          if (episodes.length > 0) {
            return {
              showId: show.id,
              episodeId: episodes[0].id,
              rssUrl: `${baseUrl}/rss/podcasts/${show.id}`,
            };
          }
        }
        return {
          showId: show.id,
          episodeId: null,
          rssUrl: `${baseUrl}/rss/podcasts/${show.id}`,
        };
      }
    } catch (_) {
      // Fall through to fallback IDs
    }
  }

  // Fallback default fixture IDs
  const fallbackShowId = __ENV.PODCAST_SHOW_ID || '11111111-1111-1111-1111-111111111111';
  const fallbackEpisodeId = __ENV.PODCAST_EPISODE_ID || '22222222-2222-2222-2222-222222222222';

  return {
    showId: fallbackShowId,
    episodeId: fallbackEpisodeId,
    rssUrl: `${baseUrl}/rss/podcasts/${fallbackShowId}`,
  };
}
