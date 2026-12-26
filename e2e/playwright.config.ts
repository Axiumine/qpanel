import { defineConfig } from '@playwright/test'

import { contextOptions } from './support/stack.ts'

const { reducedMotion, ...options } = contextOptions

// Runs inside the pinned Playwright container, against the stack of stack/up.sh (stack/test.sh). One worker: there is one
// stack, with one admin. No retry: the first-run setup cannot run twice on one install.
export default defineConfig({
  testDir: './tests',
  outputDir: './test-results',
  // The committed baselines, one folder per spec file.
  snapshotPathTemplate: 'snapshots/{testFileName}/{arg}{ext}',
  workers: 1,
  retries: 0,
  forbidOnly: true,
  reporter: [['list']],
  expect: { toHaveScreenshot: { animations: 'disabled', caret: 'hide', scale: 'css' } },
  use: { ...options, contextOptions: { reducedMotion }, trace: 'retain-on-failure' },
  projects: [
    // Creates the admin every other spec signs in as.
    { name: 'first-run', testMatch: /first-run\.setup\.ts$/ },
    { name: 'app', testMatch: /\.spec\.ts$/, dependencies: ['first-run'] }
  ]
})
