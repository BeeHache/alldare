import { ApiClient } from './apiClient';
import type { StagingEnvironmentConfig } from '../config/env';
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
const TOKEN_LOCK_FILE = path.join(os.tmpdir(), 'alldare-staging-tokens.lock');

let inFlightResolution: Promise<ResolvedAuth> | null = null;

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
    const tmpFile = `${TOKEN_CACHE_FILE}.${process.pid}.tmp`;
    fs.writeFileSync(tmpFile, JSON.stringify(data), 'utf-8');
    fs.renameSync(tmpFile, TOKEN_CACHE_FILE);
  } catch {
    // Ignore cache write errors
  }
}

async function acquireFileLock(timeoutMs = 25000): Promise<() => void> {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const fd = fs.openSync(TOKEN_LOCK_FILE, 'wx');
      fs.writeFileSync(fd, String(process.pid));
      fs.closeSync(fd);
      return () => {
        try {
          fs.unlinkSync(TOKEN_LOCK_FILE);
        } catch {
          // Ignore unlock errors
        }
      };
    } catch {
      try {
        const stat = fs.statSync(TOKEN_LOCK_FILE);
        if (Date.now() - stat.mtimeMs > 30000) {
          fs.unlinkSync(TOKEN_LOCK_FILE);
          continue;
        }
      } catch {
        // File vanished between checks
      }
      await new Promise((resolve) => setTimeout(resolve, 250));
    }
  }
  return () => {};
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
  pass: string,
  allowEphemeralFallback: boolean
): Promise<string> {
  try {
    return await loginWithRetry(client, login, pass, 2);
  } catch (err: any) {
    const email = login.includes('@') ? login : `${login}@staging.alldare.online`;
    const regRes = await client.post('/api/v1/auth/register', {
      login,
      password: pass,
      email,
      displayName: login,
    });

    if (regRes.status === 201 || regRes.status === 200) {
      return await loginWithRetry(client, login, pass, 3);
    }

    if (allowEphemeralFallback) {
      const dayStamp = new Date().toISOString().slice(0, 10).replace(/-/g, '');
      const fallbackLogin = `${login}_${dayStamp}`;
      try {
        return await loginWithRetry(client, fallbackLogin, pass, 1);
      } catch {
        const fbReg = await client.post('/api/v1/auth/register', {
          login: fallbackLogin,
          password: pass,
          email: `${fallbackLogin}@staging.alldare.online`,
          displayName: fallbackLogin,
        });
        if (fbReg.status === 201 || fbReg.status === 200) {
          return await loginWithRetry(client, fallbackLogin, pass, 2);
        }
      }

      // If both base and day-stamped accounts exist with a prior password, provision a run-scoped account once
      const runStamp = `${Date.now().toString(36)}${Math.random().toString(36).slice(2, 5)}`;
      const runScopedLogin = `${login}_${runStamp}`.slice(0, 48);
      const runReg = await client.post('/api/v1/auth/register', {
        login: runScopedLogin,
        password: pass,
        email: `${runScopedLogin}@staging.alldare.online`,
        displayName: runScopedLogin,
      });
      if (runReg.status === 201 || runReg.status === 200) {
        return await loginWithRetry(client, runScopedLogin, pass, 3);
      }
    }
    throw err;
  }
}

async function resolveAuthClientsInternal(config: StagingEnvironmentConfig): Promise<ResolvedAuth> {
  const releaseLock = await acquireFileLock();
  try {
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
    const hasExplicitA = Boolean(config.userAEmail);
    const hasExplicitB = Boolean(config.userBEmail);

    const userA = config.userAEmail || 'staging_tenant_a';
    const passA = config.userAPassword || 'StagingPass123!#';
    const userB = config.userBEmail || 'staging_tenant_b';
    const passB = config.userBPassword || 'StagingPass123!#';

    if (!tokenA) {
      tokenA = await loginOrRegister(anonymousClient, userA, passA, !hasExplicitA);
    }

    if (!tokenB) {
      tokenB = await loginOrRegister(anonymousClient, userB, passB, !hasExplicitB);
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
  } finally {
    releaseLock();
  }
}

export async function resolveAuthClients(config: StagingEnvironmentConfig): Promise<ResolvedAuth> {
  if (!inFlightResolution) {
    inFlightResolution = resolveAuthClientsInternal(config).finally(() => {
      inFlightResolution = null;
    });
  }
  return inFlightResolution;
}
