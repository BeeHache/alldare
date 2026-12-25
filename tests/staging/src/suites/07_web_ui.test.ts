import { describe, it, expect } from 'vitest';
import { loadConfig } from '../config/env';
import { ApiClient } from '../client/apiClient';

function resolveWebUrl(baseUrl: string): string {
  const url = new URL(baseUrl);
  if (url.hostname === 'localhost' || url.hostname === '127.0.0.1') {
    return baseUrl;
  }
  if (url.hostname.startsWith('api.')) {
    url.hostname = url.hostname.replace(/^api\./, '');
  } else if (url.hostname.startsWith('api-')) {
    url.hostname = url.hostname.replace(/^api-/, '');
  }
  return url.origin;
}

function resolvePublisherUrl(baseUrl: string): string {
  const url = new URL(baseUrl);
  if (url.hostname === 'localhost' || url.hostname === '127.0.0.1') {
    return baseUrl;
  }
  if (url.hostname.includes('staging.harborline.social')) {
    url.hostname = 'publisher-staging.harborline.social';
  } else if (url.hostname.startsWith('api.')) {
    url.hostname = url.hostname.replace(/^api\./, 'publisher.');
  } else if (url.hostname.includes('.local')) {
    url.hostname = 'publisher.harborline.local';
  } else if (url.hostname.includes('.online')) {
    url.hostname = 'publisher.harborline.social';
  }
  return url.origin;
}

describe('Suite 07: Public Web UIs, SPAs & Edge Security Headers', () => {
  const config = loadConfig();
  const apiClient = new ApiClient(config.baseUrl);
  const webClient = new ApiClient(resolveWebUrl(config.baseUrl));
  const publisherClient = new ApiClient(resolvePublisherUrl(config.baseUrl));

  it('Apex Landing Page delivers valid HTML with brand assets and dark theme', async () => {
    const res = await webClient.get('/', {
      Accept: 'text/html,application/xhtml+xml',
    });
    expect(res.status).toBe(200);
    expect(res.rawText).toContain('<!doctype html>');
    expect(res.rawText).toContain('Harborline');
    expect(res.rawText).toContain('data-theme="dark"');
  });

  it('Apex Landing Page enforces defense-in-depth HTTP security headers', async () => {
    const res = await webClient.get('/');
    expect(res.status).toBe(200);
    expect(res.headers.get('x-frame-options')).toBe('DENY');
    expect(res.headers.get('x-content-type-options')).toBe('nosniff');
    expect(res.headers.get('permissions-policy')).toBeTruthy();
    expect(res.headers.get('x-request-id')).toBeTruthy();
  });

  it('Creator Studio SPA delivers Angular single-page application shell', async () => {
    const res = await publisherClient.get('/', {
      Accept: 'text/html,application/xhtml+xml',
    });
    expect(res.status).toBe(200);
    expect(res.rawText).toContain('<!doctype html>');
    expect(
      res.rawText.includes('<app-root>') || res.rawText.includes('Harborline Publisher')
    ).toBe(true);
  });

  it('Edge gateway preserves caller-supplied X-Request-ID for distributed tracing', async () => {
    const customTraceId = `trace-staging-${Date.now()}`;
    const res = await apiClient.get('/health', {
      'X-Request-ID': customTraceId,
    });
    expect(res.status).toBe(200);
    expect(res.headers.get('x-request-id')).toBe(customTraceId);
  });
});
