import { test, expect } from '@playwright/test';

test.describe('Authentication & Protected Route Flow', () => {
  test('redirects unauthenticated users to login page', async ({ page }) => {
    // Attempt to access protected dashboard directly
    await page.goto('/dashboard');

    // Should redirect to login or show login form
    await page.waitForURL((url) => url.pathname.includes('/login') || url.pathname.includes('/auth'), {
      timeout: 10_000,
    });

    // Verify login interface presence
    const currentUrl = page.url();
    expect(currentUrl).toMatch(/\/(login|auth)/);
  });

  test('renders passwordless Social SSO options on login page', async ({ page }) => {
    await page.goto('/login');

    // Public authentication is strictly passwordless Social SSO
    await expect(page.locator('input[type="password"]')).toHaveCount(0);
    const ssoLinks = page.locator('a[href*="/oauth2/authorization/"], button:has-text("Google"), button:has-text("GitHub")');
    await expect(ssoLinks.first()).toBeVisible();
  });
});
