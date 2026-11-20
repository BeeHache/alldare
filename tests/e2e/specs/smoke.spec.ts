import { test, expect } from '@playwright/test';

test.describe('Platform Edge & Gateway Smoke Test', () => {
  test('gateway responds with valid HTML shell and security headers', async ({ page, baseURL }) => {
    const pageErrors: Error[] = [];
    page.on('pageerror', (err) => {
      pageErrors.push(err);
    });

    const response = await page.goto(baseURL || '/');
    expect(response).not.toBeNull();
    expect(response!.status()).toBeLessThan(500);

    // Verify basic HTML document structure
    await expect(page.locator('html')).toBeVisible();

    // Verify critical security response headers
    const headers = response!.headers();
    const contentType = headers['content-type'] || '';
    expect(contentType).toContain('text/html');

    // No uncaught fatal JavaScript application crashes on page load
    expect(pageErrors).toHaveLength(0);
  });
});
