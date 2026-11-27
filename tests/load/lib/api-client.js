import http from 'k6/http';

export function getTargetConfig() {
  const targetUrl = __ENV.TARGET_URL || 'http://localhost:8080';
  const hostHeader = __ENV.TARGET_HOST_HEADER || '';
  const bearerToken = __ENV.AUTH_BEARER_TOKEN || '';

  const headers = {
    'Accept': 'application/json, audio/mpeg, application/rss+xml, application/xml',
    'User-Agent': 'Alldare-k6-LoadTest/1.0',
  };

  if (hostHeader) {
    headers['Host'] = hostHeader;
  }
  if (bearerToken) {
    headers['Authorization'] = `Bearer ${bearerToken}`;
  }

  return {
    baseUrl: targetUrl.replace(/\/$/, ''),
    headers,
    hasAuth: Boolean(bearerToken),
  };
}

/**
 * Discovers or falls back to a podcast show slug and episode ID matching PodcastRoutes.java:
 *   - Show list (authenticated): GET /api/v1/podcasts/shows
 *   - Episodes list:             GET /api/v1/podcasts/shows/{showId}/episodes
 *   - Public RSS 2.0 feed:       GET /podcasts/shows/{slug}/rss.xml
 *   - Chunked MP3 stream proxy:  GET /podcasts/stream/{episodeId}.mp3
 */
export function discoverOrSeedShow(config) {
  const { baseUrl, headers, hasAuth } = config;

  // Allow explicit overrides via environment
  if (__ENV.PODCAST_SHOW_SLUG && __ENV.PODCAST_EPISODE_ID) {
    return {
      showId: __ENV.PODCAST_SHOW_ID || '11111111-1111-1111-1111-111111111111',
      showSlug: __ENV.PODCAST_SHOW_SLUG,
      episodeId: __ENV.PODCAST_EPISODE_ID,
      rssUrl: `${baseUrl}/podcasts/shows/${__ENV.PODCAST_SHOW_SLUG}/rss.xml`,
      streamUrl: `${baseUrl}/podcasts/stream/${__ENV.PODCAST_EPISODE_ID}.mp3`,
    };
  }

  // Try authenticated API discovery when AUTH_BEARER_TOKEN is provided
  if (hasAuth) {
    const listRes = http.get(`${baseUrl}/api/v1/podcasts/shows`, {
      headers,
      tags: { type: 'metadata' },
    });

    if (listRes.status === 200) {
      try {
        const data = JSON.parse(listRes.body);
        const items = Array.isArray(data) ? data : (data.content || []);
        if (items.length > 0) {
          const publicShow = items.find((s) => s.isPublic && s.slug) || items[0];
          const showSlug = publicShow.slug || publicShow.id;
          const episodesRes = http.get(`${baseUrl}/api/v1/podcasts/shows/${publicShow.id}/episodes`, {
            headers,
            tags: { type: 'metadata' },
          });
          if (episodesRes.status === 200) {
            const epData = JSON.parse(episodesRes.body);
            const episodes = Array.isArray(epData) ? epData : (epData.content || []);
            const publishedEp = episodes.find((e) => !e.isDraft) || episodes[0];
            if (publishedEp) {
              return {
                showId: publicShow.id,
                showSlug,
                episodeId: publishedEp.id,
                rssUrl: `${baseUrl}/podcasts/shows/${showSlug}/rss.xml`,
                streamUrl: `${baseUrl}/podcasts/stream/${publishedEp.id}.mp3`,
              };
            }
          }
          return {
            showId: publicShow.id,
            showSlug,
            episodeId: null,
            rssUrl: `${baseUrl}/podcasts/shows/${showSlug}/rss.xml`,
            streamUrl: null,
          };
        }
      } catch (_) {
        // Fall through to fallback fixture IDs
      }
    }
  }

  // Fallback fixture identifiers (exercises full OpenResty -> alldare-podcasts pipeline)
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
