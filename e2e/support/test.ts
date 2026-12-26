import type { BrowserContext, Locator, Page } from '@playwright/test'
import { expect, test as base } from '@playwright/test'

import { pace } from './pace.ts'
import { admin, contextOptions, ORIGIN } from './stack.ts'

/** Nothing outside the app is ever asked: no map tile, no geocoder, no Sentry. The stack has no network either. */
const blockOutside = async (context: BrowserContext): Promise<void> => {
  const { host } = new URL(ORIGIN)

  await context.route(
    (url) => url.host !== host,
    (route) => route.abort()
  )
}

/** Every context of a spec, its own ones too, goes through this before its first page. */
export const prepare = async (context: BrowserContext): Promise<void> => {
  await blockOutside(context)
  await pace(context)
}

/** Fills the login form that is on the page, and waits for the dashboard. */
export const submitLogin = async (page: Page, password: string = admin.password, email: string = admin.email): Promise<void> => {
  await page.getByLabel('Email', { exact: true }).fill(email)
  await page.getByLabel('Password', { exact: true }).fill(password)
  await page.getByRole('button', { name: 'Login' }).click()
  await expectDashboard(page)
}

/** The dashboard with its figures on it, not the loading line. */
export const expectDashboard = async (page: Page): Promise<void> => {
  await expect(page.getByRole('heading', { name: 'Dashboard' })).toBeVisible()
  await expect(page.getByText('Active clients')).toBeVisible()
}

/** Goes to a section through the side menu: no page load, so no refresh is spent. */
export const openSection = async (
  page: Page,
  name: 'Dashboard' | 'Clients' | 'Domains' | 'Datacenters' | 'Instances' | 'SSH identities' | 'Audit log' | 'Settings'
): Promise<void> => {
  await closeToasts(page)
  await page.getByRole('navigation', { name: 'Main menu' }).getByRole('link', { name, exact: true }).click()
}

/** A toast that says `text`, a notice or an error. */
export const toast = (page: Page, text: string | RegExp): Locator => page.locator('li[data-tone]').filter({ hasText: text })

export const expectToast = async (page: Page, text: string | RegExp): Promise<void> => {
  await expect(toast(page, text).first()).toBeVisible()
}

/**
 * Holds or releases the clock of the toasts, which Radix stops while the pointer moves over their list: a notice must not
 * leave between the two shots of a picture on a loaded host. No pointer is moved, so nothing is drawn as hovered.
 */
const holdToasts = async (page: Page, held: boolean): Promise<void> => {
  await page.evaluate((hold) => {
    for (const list of document.querySelectorAll('ol[tabindex="-1"]')) {
      if (hold) list.dispatchEvent(new PointerEvent('pointermove', { bubbles: true }))
      else list.parentElement?.dispatchEvent(new PointerEvent('pointerleave'))
    }
  }, held)
}

/** Closes every toast on the page: an error stays until then, and a notice would be in some pictures and not in others. */
export const closeToasts = async (page: Page): Promise<void> => {
  const close = page.getByRole('button', { name: 'Close notification' })

  // A notice may leave by itself between the count and the click.
  for (let left = 10; left > 0 && (await close.count()) > 0; left -= 1) {
    await close
      .first()
      .click({ timeout: 15_000 })
      .catch(() => undefined)
  }
}

/** Presses the button of the confirmation dialog that is open. */
export const confirmDialog = async (page: Page, name: string | RegExp): Promise<void> => {
  await page.getByRole('alertdialog').getByRole('button', { name, exact: typeof name === 'string' }).click()
  await expect(page.getByRole('alertdialog')).toBeHidden()
}

export interface ScreenOptions {
  /** Keep the toasts in the picture: for the picture of a refusal. Without it they are closed first. */
  toasts?: boolean
}

/**
 * Compares the page with its baseline, the whole of it: the window is made as tall as what the page scrolls. Dates,
 * times and counts of days change from run to run, so they are masked.
 */
export const expectScreen = async (page: Page, name: string, mask: Locator[] = [], options: ScreenOptions = {}): Promise<void> => {
  // A part of the page that is still being read would be in the picture, or not, as the host is busy.
  await expect(page.getByText(/^Loading .+…$/)).toHaveCount(0)

  if (options.toasts === true) await holdToasts(page, true)
  else await closeToasts(page)

  // A focused button or link may show its tooltip.
  await page.evaluate(() => {
    const focused = document.activeElement
    if (focused instanceof HTMLButtonElement || focused instanceof HTMLAnchorElement) focused.blur()
  })
  // Away from every button: no hover colour and no tooltip in the picture.
  await page.mouse.move(0, 0)

  const size = page.viewportSize() ?? { width: 1280, height: 900 }
  const below = await page.evaluate(() => {
    const main = document.querySelector('main')
    if (main === null) return 0
    main.scrollTop = 0
    return main.scrollHeight - main.clientHeight
  })
  if (below > 0) await page.setViewportSize({ width: size.width, height: size.height + below })

  try {
    await expect(page).toHaveScreenshot(name, {
      mask: [
        page.locator('time'),
        page.getByText(/\d{2}\/\d{2}\/\d{4}/),
        // The badge of what is left until a date, or since one: one less tomorrow. The filter's "30 days" buttons are
        // not badges and stay in the picture.
        page.locator('span.rounded-full').filter({ hasText: /^(Expired )?[\d,]+ days?( ago)?$|^Expires today$/ }),
        page.getByRole('meter'),
        ...mask
      ]
    })
  } finally {
    if (below > 0) await page.setViewportSize(size)
    if (options.toasts === true) await holdToasts(page, false)
  }
}

export const test = base.extend<object, { signedInPage: Page }>({
  context: async ({ context }, use) => {
    await prepare(context)
    await use(context)
  },

  /**
   * A page signed in once per worker and shared by the specs that ask for it: nginx limits logins, and a refresh cookie
   * works once, so a saved copy of it cannot be handed to several contexts. A spec that signs out uses `page` instead.
   */
  signedInPage: [
    async ({ browser }, use) => {
      const context = await browser.newContext(contextOptions)
      await prepare(context)
      const page = await context.newPage()
      page.setDefaultTimeout(60_000)
      await page.goto('/login')
      await submitLogin(page)
      await use(page)
      await context.close()
    },
    { scope: 'worker' }
  ]
})

export { expect }
