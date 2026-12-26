import { defineConfig } from '@playwright/test'

import { contextOptions } from './support/stack.ts'

const { reducedMotion, ...options } = contextOptions

// Runs inside the pinned Playwright container, against the stack of stack/up.sh (stack/test.sh). One worker: there is one
// stack, with one admin. No retry: the first-run setup cannot run twice on one install. The tests run in parallel one
// level up, each on an install of its own (stack/run.sh).
export default defineConfig({
  testDir: './tests',
  outputDir: './test-results',
  // The committed baselines, one folder per spec file.
  snapshotPathTemplate: 'snapshots/{testFileName}/{arg}{ext}',
  workers: 1,
  retries: 0,
  forbidOnly: true,
  // A test walks a whole feature, waits its turn at the edge (support/pace.ts) and shares the host with as many
  // installs as it has cores: the timeouts are for a loaded machine.
  timeout: 600_000,
  reporter: [['list']],
  expect: { timeout: 90_000, toHaveScreenshot: { animations: 'disabled', caret: 'hide', scale: 'css' } },
  use: { ...options, contextOptions: { reducedMotion }, trace: 'retain-on-failure', actionTimeout: 60_000 },
  projects: [
    // Creates the admin every other spec signs in as.
    { name: 'first-run', testMatch: /first-run\.setup\.ts$/ },
    { name: 'app', testMatch: /\.spec\.ts$/, dependencies: ['first-run'] }
  ]
})
