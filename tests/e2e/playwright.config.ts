import { defineConfig, devices } from '@playwright/test';
import * as dotenv from 'dotenv';
import * as path from 'path';
import { fileURLToPath } from 'url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);

// Load optional .env from tests/e2e or root
dotenv.config({ path: path.resolve(__dirname, '.env') });
dotenv.config({ path: path.resolve(__dirname, '../../.env') });

const BASE_URL = process.env.E2E_BASE_URL || 'http://127.0.0.1:3000';

export default defineConfig({
  testDir: './specs',
  outputDir: 'test-results',
  timeout: 30_000,
  expect: {
    timeout: 5_000,
  },
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 2 : 0,
  workers: process.env.CI ? 1 : undefined,
  reporter: [
    ['list'],
    ['html', { outputFolder: 'playwright-report', open: 'never' }],
  ],
  use: {
    baseURL: BASE_URL,
    trace: 'on-first-retry',
    screenshot: 'only-on-failure',
    video: 'on-first-retry',
    actionTimeout: 10_000,
    navigationTimeout: 15_000,
  },
  projects: [
    {
      name: 'desktop-chromium',
      use: {
        ...devices['Desktop Chrome'],
        viewport: { width: 1440, height: 900 },
      },
    },
    {
      name: 'mobile-chromium',
      use: {
        ...devices['Pixel 7'],
      },
    },
    ...(process.env.CI || process.env.ENABLE_WEBKIT === 'true'
      ? [
          {
            name: 'mobile-webkit',
            use: {
              ...devices['iPhone 14'],
            },
          },
        ]
      : []),
  ],
  webServer:
    !process.env.E2E_BASE_URL ||
    process.env.E2E_BASE_URL.includes('localhost') ||
    process.env.E2E_BASE_URL.includes('127.0.0.1')
      ? {
          command: 'node ./mock-server.js',
          url: BASE_URL,
          reuseExistingServer: true,
          timeout: 10_000,
        }
      : undefined,
});
