import { loadConfig } from '../config/env';
import { resolveAuthClients } from '../client/authHelper';

export async function setup(): Promise<void> {
  if (process.env.STAGING_SKIP_GLOBAL_AUTH === 'true') {
    return;
  }
  try {
    const config = loadConfig();
    await resolveAuthClients(config);
  } catch (err: any) {
    console.warn(`[globalAuthSetup] Deferred token bootstrap to suite hooks: ${err?.message || err}`);
  }
}
