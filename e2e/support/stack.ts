import type { BrowserContextOptions } from '@playwright/test'

/** The one origin of the stack: the `server_name` of nginx/sites-available/qpanel.conf, used as it is. */
export const ORIGIN = 'https://qpanel.example.internal'

/** The same browser for every context: a baseline is only as stable as what draws it. */
export const contextOptions: BrowserContextOptions = {
  baseURL: ORIGIN,
  // The certificate is made for this run alone and signed by nobody.
  ignoreHTTPSErrors: true,
  viewport: { width: 1280, height: 900 },
  deviceScaleFactor: 1,
  locale: 'en-US',
  timezoneId: 'UTC',
  colorScheme: 'light',
  reducedMotion: 'reduce'
}

/** A value stack/up.sh made for this run. */
const fromStack = (name: string): string => {
  const value = process.env[name]

  if (value === undefined || value === '') throw new Error(`${name} is not set: run the specs through stack/test.sh`)

  return value
}

/** The one admin of the install. The first-run setup creates it. */
export const admin = {
  email: 'admin@example.com',
  get password(): string {
    return fromStack('E2E_ADMIN_PASSWORD')
  }
}

/** The setup token the public authorization service printed at boot. */
export const setupToken = (): string => fromStack('E2E_SETUP_TOKEN')
