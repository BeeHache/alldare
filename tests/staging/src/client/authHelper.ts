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
      // Invalidate if over 30 minutes old or different baseUrl
      if (data.baseUrl === baseUrl && Date.now() - data.timestamp < 30 * 60 * 1000) {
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
  maxRetries = 3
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

    if (res.status === 429 && attempt < maxRetries) {
      // Exponential backoff with jitter on rate-limit
      const delay = attempt * 1000 + Math.floor(Math.random() * 500);
      await new Promise((resolve) => setTimeout(resolve, delay));
      continue;
    }

    throw new Error(`Failed to authenticate ${login}: HTTP ${res.status} ${res.rawText}`);
  }
  throw new Error(`Authentication timed out for ${login} after ${maxRetries} attempts`);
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

  // Resolve Token A
  if (!tokenA && config.userAEmail && config.userAPassword) {
    tokenA = await loginWithRetry(anonymousClient, config.userAEmail, config.userAPassword);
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
    tokenB = await loginWithRetry(anonymousClient, config.userBEmail, config.userBPassword);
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

  writeCachedTokens(config.baseUrl, tokenA, tokenB);

  const clientA = new ApiClient(config.baseUrl, tokenA);
  const clientB = new ApiClient(config.baseUrl, tokenB);

  return { clientA, clientB, tokenA, tokenB };
}
