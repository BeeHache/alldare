import { ApiClient } from './apiClient';
import { StagingEnvironmentConfig } from '../config/env';
import * as fs from 'fs';
import * as path from 'path';
import * as os from 'os';

export interface ResolvedAuth {
  clientA: ApiClient;
  clientB: ApiClient;
  tokenA: string;
  tokenB: string;
}

const TOKEN_CACHE_FILE = path.join(os.tmpdir(), 'alldare-staging-tokens.json');

interface TokenCache {
  baseUrl: string;
  tokenA?: string;
  tokenB?: string;
  timestamp: number;
}

function readCachedTokens(baseUrl: string): { tokenA?: string; tokenB?: string } {
  try {
    if (fs.existsSync(TOKEN_CACHE_FILE)) {
      const data: TokenCache = JSON.parse(fs.readFileSync(TOKEN_CACHE_FILE, 'utf-8'));
      // Invalidate if over 10 minutes old (tokens expire in 15m) or different baseUrl
      if (data.baseUrl === baseUrl && Date.now() - data.timestamp < 10 * 60 * 1000) {
        return { tokenA: data.tokenA, tokenB: data.tokenB };
      }
    }
  } catch {
    // Ignore cache read errors
  }
  return {};
}

function writeCachedTokens(baseUrl: string, tokenA?: string, tokenB?: string): void {
  try {
    const data: TokenCache = {
      baseUrl,
      tokenA,
      tokenB,
      timestamp: Date.now(),
    };
    fs.writeFileSync(TOKEN_CACHE_FILE, JSON.stringify(data), 'utf-8');
  } catch {
    // Ignore cache write errors
  }
}

async function loginWithRetry(
  client: ApiClient,
  login: string,
  pass: string,
  maxRetries = 4
): Promise<string> {
  let attempt = 0;
  while (attempt < maxRetries) {
    attempt++;
    const res = await client.post('/api/v1/auth/login', {
      login,
      password: pass,
    });

    if (res.status === 200 && res.data?.accessToken) {
      return res.data.accessToken;
    }

    if ((res.status === 429 || res.status === 502 || res.status === 503 || res.status === 504) && attempt < maxRetries) {
      // Exponential backoff with jitter on rate-limit or gateway warmup
      const delay = attempt * 1500 + Math.floor(Math.random() * 500);
      await new Promise((resolve) => setTimeout(resolve, delay));
      continue;
    }

    throw new Error(`Failed to authenticate ${login}: HTTP ${res.status} ${res.rawText}`);
  }
  throw new Error(`Authentication timed out for ${login} after ${maxRetries} attempts`);
}

async function loginOrRegister(
  client: ApiClient,
  login: string,
  pass: string
): Promise<string> {
  try {
    return await loginWithRetry(client, login, pass, 2);
  } catch (err: any) {
    // If login failed, attempt to register tenant account
    const email = login.includes('@') ? login : `${login}@staging.alldare.online`;
    const regRes = await client.post('/api/v1/auth/register', {
      login,
      password: pass,
      email,
      displayName: login,
    });

    if (regRes.status === 201 || regRes.status === 200 || regRes.status === 409) {
      return await loginWithRetry(client, login, pass, 3);
    }
    throw err;
  }
}

export async function resolveAuthClients(config: StagingEnvironmentConfig): Promise<ResolvedAuth> {
  let tokenA = config.authTokenA;
  let tokenB = config.authTokenB;

  const cached = readCachedTokens(config.baseUrl);
  if (!tokenA && cached.tokenA) {
    tokenA = cached.tokenA;
  }
  if (!tokenB && cached.tokenB) {
    tokenB = cached.tokenB;
  }

  const anonymousClient = new ApiClient(config.baseUrl);

  // Fallback test credentials if not explicitly passed in environment
  const userA = config.userAEmail || 'staging_tenant_a';
  const passA = config.userAPassword || 'StagingPass123!#';
  const userB = config.userBEmail || 'staging_tenant_b';
  const passB = config.userBPassword || 'StagingPass123!#';

  // Resolve Token A
  if (!tokenA) {
    tokenA = await loginOrRegister(anonymousClient, userA, passA);
  }

  // Resolve Token B
  if (!tokenB) {
    tokenB = await loginOrRegister(anonymousClient, userB, passB);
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

  writeCachedTokens(config.baseUrl, tokenA, tokenB);

  const clientA = new ApiClient(config.baseUrl, tokenA);
  const clientB = new ApiClient(config.baseUrl, tokenB);

  return { clientA, clientB, tokenA, tokenB };
}
