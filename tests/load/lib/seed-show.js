import { getTargetConfig, discoverOrSeedShow } from './api-client.js';

export const options = {
  insecureSkipTLSVerify: true,
  vus: 1,
  iterations: 1,
};

export default function () {
  const config = getTargetConfig();
  const showData = discoverOrSeedShow(config);
  console.log(`SEEDED_SHOW_SLUG=${showData.showSlug}`);
  console.log(`SEEDED_SHOW_ID=${showData.showId}`);
  console.log(`SEEDED_EPISODE_ID=${showData.episodeId}`);
}
