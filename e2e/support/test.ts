import type { BrowserContext, Locator, Page } from '@playwright/test'
import { expect, test as base } from '@playwright/test'

import { admin, contextOptions, ORIGIN } from './stack.ts'

/** Nothing outside the app is ever asked: no map tile, no geocoder, no Sentry. The stack has no network either. */
const blockOutside = async (context: BrowserContext): Promise<void> => {
  const { host } = new URL(ORIGIN)

  await context.route(
    (url) => url.host !== host,
    (route) => route.abort()
  )
}

/** Fills the login form that is on the page, and waits for the dashboard. */
export const submitLogin = async (page: Page): Promise<void> => {
  await page.getByLabel('Email', { exact: true }).fill(admin.email)
  await page.getByLabel('Password', { exact: true }).fill(admin.password)
  await page.getByRole('button', { name: 'Login' }).click()
  await expectDashboard(page)
}

/** The dashboard with its figures on it, not the loading line. */
export const expectDashboard = async (page: Page): Promise<void> => {
  await expect(page.getByRole('heading', { name: 'Dashboard' })).toBeVisible()
  await expect(page.getByText('Active clients')).toBeVisible()
}

/** Compares the page with its baseline. Dates and times change from run to run, so they are masked. */
export const expectScreen = async (page: Page, name: string, mask: Locator[] = []): Promise<void> => {
  // Away from every button: no hover colour and no tooltip in the picture.
  await page.mouse.move(0, 0)
  await expect(page).toHaveScreenshot(name, { mask: [page.locator('time'), page.getByText(/\d{2}\/\d{2}\/\d{4}/), ...mask] })
}

export const test = base.extend<object, { signedInPage: Page }>({
  context: async ({ context }, use) => {
    await blockOutside(context)
    await use(context)
  },

  /**
   * A page signed in once per worker and shared by the specs that ask for it: nginx limits logins, and a refresh cookie
   * works once, so a saved copy of it cannot be handed to several contexts. A spec that signs out uses `page` instead.
   */
  signedInPage: [
    async ({ browser }, use) => {
      const context = await browser.newContext(contextOptions)
      await blockOutside(context)
      const page = await context.newPage()
      await page.goto('/login')
      await submitLogin(page)
      await use(page)
      await context.close()
    },
    { scope: 'worker' }
  ]
})

export { expect }
