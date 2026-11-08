export function generateRunId(): string {
  const timestamp = Date.now();
  const randomSuffix = Math.floor(Math.random() * 10000);
  return `${timestamp}_${randomSuffix}`;
}

export function buildShowPayload(runId: string) {
  return {
    title: `Staging E2E Show ${runId}`,
    slug: `staging-show-${runId}`,
    description: `Automated staging functional test show instance ${runId}`,
    language: 'en',
    explicitContent: false,
  };
}

export function buildEpisodePayload(showId: string, runId: string, isDraft = true) {
  return {
    showId,
    title: `Episode ${runId} (Draft: ${isDraft})`,
    description: `Automated staging isolation test episode ${runId}`,
    durationSeconds: 120,
    mediaUrl: `https://media-staging.alldare.online/test-${runId}.mp3`,
    isDraft,
  };
}
