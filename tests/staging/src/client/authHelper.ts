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

const TOKEN_CACHE_FILE = path.join(os.tmpdir(), 'harborline-staging-tokens.json');
const TOKEN_LOCK_FILE = path.join(os.tmpdir(), 'harborline-staging-tokens.lock');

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

function mergeCookies(existing: Map<string, string>, setCookieHeaders: string[]): void {
  for (const header of setCookieHeaders) {
    const pair = header.split(';')[0]?.trim();
    if (!pair) continue;
    const eqIndex = pair.indexOf('=');
    if (eqIndex > 0) {
      existing.set(pair.slice(0, eqIndex).trim(), pair.slice(eqIndex + 1).trim());
    }
  }
}

function formatCookieHeader(cookies: Map<string, string>): string {
  return Array.from(cookies.entries())
    .map(([k, v]) => `${k}=${v}`)
    .join('; ');
}

function resolveRedirectUrl(baseUrl: string, location: string): string {
  return new URL(location, baseUrl).toString();
}

async function loginWithMockOidc(baseUrl: string, username: string): Promise<string | null> {
  const normalizedBase = baseUrl.replace(/\/$/, '');
  const subject = username.includes('@') ? username.split('@')[0] : username;
  const email = username.includes('@') ? username : `${username}@staging.harborline.social`;
  const cookies = new Map<string, string>();

  const startRes = await fetch(`${normalizedBase}/oauth2/authorization/google`, {
    method: 'GET',
    redirect: 'manual',
  });
  mergeCookies(cookies, startRes.headers.getSetCookie?.() ?? []);

  const authorizeLocation = startRes.headers.get('location');
  if (startRes.status < 300 || startRes.status >= 400 || !authorizeLocation) {
    console.warn(`[authHelper] OIDC initiation failed (${startRes.status}) at ${normalizedBase}/oauth2/authorization/google`);
    return null;
  }

  const authorizeUrl = resolveRedirectUrl(normalizedBase, authorizeLocation);
  if (!authorizeUrl.includes('mock-oauth2')) {
    console.warn(`[authHelper] OIDC provider is not mock-oauth2 (${authorizeUrl}); skipping mock OIDC login`);
    return null;
  }

  const claims = JSON.stringify({
    email,
    name: subject,
    email_verified: true,
  });
  const formBody = new URLSearchParams({
    username: subject,
    claims,
  });

  const mockAuthRes = await fetch(authorizeUrl, {
    method: 'POST',
    redirect: 'manual',
    headers: {
      'Content-Type': 'application/x-www-form-urlencoded',
      ...(cookies.size > 0 ? { Cookie: formatCookieHeader(cookies) } : {}),
    },
    body: formBody.toString(),
  });
  mergeCookies(cookies, mockAuthRes.headers.getSetCookie?.() ?? []);

  const callbackLocation = mockAuthRes.headers.get('location');
  if (mockAuthRes.status < 300 || mockAuthRes.status >= 400 || !callbackLocation) {
    console.warn(`[authHelper] mock-oauth2 login failed (${mockAuthRes.status}) at ${authorizeUrl}`);
    return null;
  }

  const callbackUrl = resolveRedirectUrl(normalizedBase, callbackLocation);
  const callbackRes = await fetch(callbackUrl, {
    method: 'GET',
    redirect: 'manual',
    headers: cookies.size > 0 ? { Cookie: formatCookieHeader(cookies) } : {},
  });
  mergeCookies(cookies, callbackRes.headers.getSetCookie?.() ?? []);

  const finalLocation = callbackRes.headers.get('location');
  if (finalLocation) {
    const token = new URL(resolveRedirectUrl(normalizedBase, finalLocation)).searchParams.get('token');
    if (token) {
      return token;
    }
  }

  const cookieToken = cookies.get('harborline_auth_token');
  if (cookieToken) {
    return cookieToken;
  }

  console.warn(`[authHelper] OIDC callback did not yield a JWT (${callbackRes.status}) at ${callbackUrl}`);
  return null;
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

    const userA = config.userAEmail || 'staging_tenant_a';
    const userB = config.userBEmail || 'staging_tenant_b';

    if (!tokenA) {
      tokenA = (await loginWithMockOidc(config.baseUrl, userA)) ?? undefined;
    }

    if (!tokenB) {
      tokenB = (await loginWithMockOidc(config.baseUrl, userB)) ?? undefined;
    }

    if (!tokenA) {
      throw new Error(
        'Failed to authenticate User A via Social OIDC (mock-oauth2). Provide STAGING_AUTH_TOKEN_A or ensure mock-oauth2 is reachable (optionally with STAGING_USER_A_EMAIL).'
      );
    }

    if (!tokenB) {
      throw new Error(
        'Failed to authenticate User B via Social OIDC (mock-oauth2). Provide STAGING_AUTH_TOKEN_B or ensure mock-oauth2 is reachable (optionally with STAGING_USER_B_EMAIL).'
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
