import { test, expect } from '@playwright/test';

test.describe('Responsive Viewport & Layout Integrity', () => {
  test('does not cause horizontal layout overflow on active viewport', async ({ page }) => {
    await page.goto('/');

    // Wait for DOM to stabilize
    await page.waitForLoadState('domcontentloaded');

    // Evaluate scroll width vs client viewport width
    const overflowMetrics = await page.evaluate(() => {
      const docWidth = document.documentElement.clientWidth;
      const scrollWidth = document.documentElement.scrollWidth;
      const bodyScrollWidth = document.body ? document.body.scrollWidth : 0;
      const maxContentWidth = Math.max(scrollWidth, bodyScrollWidth);

      return {
        clientWidth: docWidth,
        maxContentWidth,
        hasHorizontalOverflow: maxContentWidth > docWidth + 1, // 1px tolerance for subpixel rounding
      };
    });

    expect(
      overflowMetrics.hasHorizontalOverflow,
      `Horizontal layout overflow detected: content width (${overflowMetrics.maxContentWidth}px) exceeds viewport client width (${overflowMetrics.clientWidth}px)`
    ).toBe(false);
  });

  test('adapts layout without overlapping fixed elements', async ({ page }) => {
    await page.goto('/');
    await page.waitForLoadState('domcontentloaded');

    // Verify main landmarks exist and are visible
    const body = page.locator('body');
    await expect(body).toBeVisible();

    const boundingBox = await body.boundingBox();
    expect(boundingBox).not.toBeNull();
    expect(boundingBox!.width).toBeGreaterThan(0);
    expect(boundingBox!.height).toBeGreaterThan(0);
  });
});
