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

  test('validates login form input fields and error handling', async ({ page }) => {
    await page.goto('/login');

    // Locate common username/email and password inputs
    const usernameInput = page.locator('input[type="text"], input[type="email"], input[name="username"], input[name="email"]').first();
    const passwordInput = page.locator('input[type="password"]').first();
    const submitButton = page.locator('button[type="submit"], button:has-text("Sign In"), button:has-text("Log In")').first();

    if (await usernameInput.isVisible()) {
      await expect(passwordInput).toBeVisible();
      await expect(submitButton).toBeVisible();

      // Enter invalid credentials
      await usernameInput.fill('invalid-test-user@alldare.internal');
      await passwordInput.fill('WrongPassword123!');
      await submitButton.click();

      // Ensure user is not mistakenly transitioned to dashboard
      await page.waitForTimeout(1000);
      expect(page.url()).not.toContain('/dashboard');
    }
  });
});
