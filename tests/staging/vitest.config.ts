import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: {
    environment: 'node',
    globalSetup: ['./src/setup/globalAuthSetup.ts'],
    setupFiles: ['./src/config/setup.ts'],
    testTimeout: 30000,
    hookTimeout: 30000,
    reporters: ['default'],
    globals: true,
    fileParallelism: false,
  },
});
