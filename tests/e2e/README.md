# Harborline Platform — Playwright E2E Test Suite (`tests/e2e`)

This directory houses the **Playwright End-to-End (E2E) Browser Automation Suite** for the Harborline Platform.

It exercises real browser rendering engines (**Chromium** and **WebKit/Safari**) against the integrated microservices and web user interfaces, catching regressions in:
* Native HTML5 audio decoding, buffering, and live chunked streaming.
* Cross-origin cookies (`SameSite`, `HttpOnly`), authentication handshakes, and protected route guards.
* Mobile vs. desktop responsive layouts, CSS reflow, and horizontal overflow prevention.
* Real browser file upload workflows.

---

## 1. Quick Start

### Recommended: Via Unified Platform CLI (`./harborline`)
```bash
# Run full E2E test suite
./harborline test e2e

# Run with interactive UI mode
./harborline test e2e --ui

# Run against a specific target environment
E2E_BASE_URL="http://localhost:3000" ./harborline test e2e
```

### Direct NPM Execution
```bash
cd tests/e2e

# Install dependencies and Playwright browser binaries
npm install
npm run install:browsers

# Run headless tests across all configured projects
npm test

# Run with UI mode
npm run test:ui

# View latest HTML execution report
npm run test:report
```

---

## 2. Directory Taxonomy

```text
tests/e2e/
├── package.json              # Playwright dependencies & test scripts
├── tsconfig.json             # TypeScript configuration
├── playwright.config.ts      # Multi-project browser matrix (Chromium + WebKit)
├── fixtures/
│   └── media/sample.mp3      # Synthetic test audio fixture for playback verification
└── specs/
    ├── smoke.spec.ts         # Edge gateway response, security headers & shell load
    ├── auth.spec.ts          # Unauthenticated route guards, forms, and redirects
    ├── audio-player.spec.ts  # Native HTML5 audio engine decoding & playback events
    └── responsive.spec.ts    # Viewport scaling and overflow prevention
```

---

## 3. Configuration & Target Environments

The test suite automatically targets `http://localhost:3000` by default (Phase 0 / Staff Admin gateway). You can override this using the `E2E_BASE_URL` environment variable:

| Target Environment | `E2E_BASE_URL` |
| :--- | :--- |
| **Local Staff Admin Gateway (Droplet B)** | `http://localhost:3000` *(Default)* |
| **Local Phase 0 Gateway (Droplet Phase 0)** | `http://localhost:8080` (or `http://localhost:80`) |
| **Local Publisher UI Direct** | `http://localhost:4200` |
| **Ephemeral Staging Cloud** | `https://staging-phase0.harborline.net` |
| **Production Cloud (Verification)** | `https://harborline.net` |
