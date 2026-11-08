import { ApiClient } from './apiClient';
import { StagingEnvironmentConfig } from '../config/env';

export interface ResolvedAuth {
  clientA: ApiClient;
  clientB: ApiClient;
  tokenA: string;
  tokenB: string;
}

export async function resolveAuthClients(config: StagingEnvironmentConfig): Promise<ResolvedAuth> {
  let tokenA = config.authTokenA;
  let tokenB = config.authTokenB;

  const anonymousClient = new ApiClient(config.baseUrl);

  // Resolve Token A
  if (!tokenA && config.userAEmail && config.userAPassword) {
    const res = await anonymousClient.post('/api/v1/auth/login', {
      login: config.userAEmail,
      password: config.userAPassword,
    });
    if (res.status === 200 && res.data?.accessToken) {
      tokenA = res.data.accessToken;
    } else {
      throw new Error(`Failed to authenticate User A: HTTP ${res.status} ${res.rawText}`);
    }
  }

  // Resolve Token B
  if (!tokenB && config.userBEmail && config.userBPassword) {
    const res = await anonymousClient.post('/api/v1/auth/login', {
      login: config.userBEmail,
      password: config.userBPassword,
    });
    if (res.status === 200 && res.data?.accessToken) {
      tokenB = res.data.accessToken;
    } else {
      throw new Error(`Failed to authenticate User B: HTTP ${res.status} ${res.rawText}`);
    }
  }

  if (!tokenA) {
    throw new Error(
      'Missing credentials for User A: Provide STAGING_AUTH_TOKEN_A or STAGING_USER_A_EMAIL & STAGING_USER_A_PASSWORD'
    );
  }

  if (!tokenB) {
    throw new Error(
      'Missing credentials for User B: Provide STAGING_AUTH_TOKEN_B or STAGING_USER_B_EMAIL & STAGING_USER_B_PASSWORD'
    );
  }

  const clientA = new ApiClient(config.baseUrl, tokenA);
  const clientB = new ApiClient(config.baseUrl, tokenB);

  return { clientA, clientB, tokenA, tokenB };
}
