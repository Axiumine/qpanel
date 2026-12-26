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
  reducedMotion: 'reduce',
  // For the copy buttons: a spec reads back what they put there.
  permissions: ['clipboard-read', 'clipboard-write']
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

/** A second password, for the spec that changes the password and then puts the first one back. */
export const otherPassword = (): string => fromStack('E2E_OTHER_PASSWORD')

/** A mail the app sent, as the stack's mail server (stack/mail-sink.mjs) took it. */
export interface Mail {
  to: string
  from: string
  subject: string
  text: string
}

/** Every mail sent since the stack came up, the oldest first. */
export const sentMails = async (): Promise<Mail[]> => (await (await fetch('http://127.0.0.1:8025/mails')).json()) as Mail[]

/** Runs the daily domain reminder once, as its timer would: the exit code and what the command printed. */
export const runDomainReminders = async (): Promise<{ code: number; output: string }> =>
  (await (await fetch('http://127.0.0.1:8025/domain-reminders', { method: 'POST' })).json()) as { code: number; output: string }

/** The setup token the public authorization service printed at boot. */
export const setupToken = (): string => fromStack('E2E_SETUP_TOKEN')
