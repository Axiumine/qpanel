import type { Browser, Page } from '@playwright/test'

import { admin, contextOptions, otherPassword, sentMails } from '../support/stack.ts'
import {
  closeToasts,
  confirmDialog,
  expect,
  expectScreen,
  expectToast,
  openSection,
  prepare,
  test,
  toast
} from '../support/test.ts'

// The last file (z-): it changes the password and the address, and ends every session, the shared one included. So it signs
// in by itself, and counts: the service takes 20 logins per 15 minutes from the whole run. Serial: a test that fails may
// leave another password or address behind, and the next ones would only spend logins.
test.describe.configure({ mode: 'serial', timeout: 600_000 })

/** The public endpoint is paced hard (support/pace.ts): a login, or the login page, can wait its turn for a while. */
const SLOW = { timeout: 90_000 }

const NEW_EMAIL = 'new-admin@example.com'
const LOGIN_REFUSED = 'Invalid email or password. Check both and try again.'
const PASSWORD_WRONG = 'The current password is not correct. Type it again.'
const LINK_INVALID = 'This link is invalid or has expired. Ask for a new one in Settings.'
const EMAIL_CHANGED = 'Your email address has changed. Sign in with the new address.'
const LINK_SUBJECT = 'qPanel: confirm your new email address'
const NOTICE_SUBJECT = 'qPanel: a change of your email address was requested'

const expectLoginPage = async (page: Page): Promise<void> => {
  await expect(page).toHaveURL(/\/login$/, SLOW)
  await expect(page.getByRole('button', { name: 'Login' })).toBeVisible(SLOW)
}

const sendLogin = async (page: Page, email: string, password: string): Promise<void> => {
  await page.getByLabel('Email', { exact: true }).fill(email)
  await page.getByLabel('Password', { exact: true }).fill(password)
  await page.getByRole('button', { name: 'Login' }).click()
}

const logIn = async (page: Page, email: string, password: string): Promise<void> => {
  await sendLogin(page, email, password)
  await expect(page.getByText('Active clients')).toBeVisible(SLOW)
}

/** A browser of its own, signed in: another device of the admin. */
const newDevice = async (browser: Browser): Promise<Page> => {
  const context = await browser.newContext(contextOptions)
  await prepare(context)
  const page = await context.newPage()
  page.setDefaultTimeout(20_000)
  await page.goto('/login')
  await expectLoginPage(page)
  await logIn(page, admin.email, admin.password)

  return page
}

const openSettings = async (page: Page): Promise<void> => {
  await openSection(page, 'Settings')
  await expect(page.getByText('No ISO images yet.')).toBeVisible()
}

const passwordForm = (page: Page) => page.getByRole('region', { name: 'Change password' })
const emailForm = (page: Page) => page.getByRole('region', { name: 'Change email address' })

const changePassword = async (page: Page, current: string, next: string, repeat: string = next): Promise<void> => {
  const form = passwordForm(page)

  await form.getByLabel('Current password', { exact: true }).fill(current)
  await form.getByLabel('New password', { exact: true }).fill(next)
  await form.getByLabel('Repeat the new password', { exact: true }).fill(repeat)
  await form.getByRole('button', { name: 'Save new password' }).click()
}

const requestEmail = async (page: Page, email: string, password: string): Promise<void> => {
  const form = emailForm(page)

  await form.getByLabel('New email address', { exact: true }).fill(email)
  await form.getByLabel('Current password', { exact: true }).fill(password)
  await form.getByRole('button', { name: 'Send link' }).click()
}

/** The path of the confirmation link mailed to `to` after the first `after` mails. */
const mailedLink = async (to: string, after: number): Promise<string> => {
  const link = async (): Promise<string | undefined> => {
    const mail = (await sentMails()).slice(after).find((sent) => sent.to === to && sent.subject === LINK_SUBJECT)

    return mail === undefined ? undefined : /\/confirm-email\?token=\S+/.exec(mail.text)?.[0]
  }

  await expect.poll(link).toBeDefined()

  return (await link()) as string
}

/** Opens a mailed link and waits for the page that asks before it confirms. */
const openLink = async (page: Page, link: string): Promise<void> => {
  await page.goto(link)
  await expect(page.getByRole('button', { name: 'Confirm new email address' })).toBeVisible()
  // The token leaves the address bar at once.
  await expect(page).toHaveURL(/\/confirm-email$/)
}

const confirmLink = async (page: Page): Promise<void> => {
  await page.getByRole('button', { name: 'Confirm new email address' }).click()
  await expect(page.getByText(EMAIL_CHANGED)).toBeVisible(SLOW)
}

test('a new password ends the other sessions', async ({ browser }) => {
  const page = await newDevice(browser)
  const other = await newDevice(browser)
  const form = passwordForm(page)
  const current = form.getByLabel('Current password', { exact: true })
  const next = form.getByLabel('New password', { exact: true })
  const repeat = form.getByLabel('Repeat the new password', { exact: true })

  await test.step('what the form refuses by itself', async () => {
    await openSettings(page)
    await expectScreen(page, 'account-settings.png')

    await form.getByRole('button', { name: 'Save new password' }).click()
    await expect(page.getByText('Enter your current password.')).toBeVisible()
    await expect(current).toHaveAttribute('aria-invalid', 'true')
    await expect(next).toHaveAttribute('aria-invalid', 'true')
    await expect(repeat).toHaveAttribute('aria-invalid', 'true')
    await expectScreen(page, 'account-password-empty.png')

    await changePassword(page, 'fake-pw-1', 'fake-pw-2')
    await expect(next).toHaveAttribute('aria-invalid', 'true')
    await expect(current).toHaveAttribute('aria-invalid', 'false')
    await expectScreen(page, 'account-password-weak.png')

    await changePassword(page, 'fake-pw-1', otherPassword(), 'fake-pw-2')
    await expect(page.getByText('The two new passwords are not the same.')).toBeVisible()
    await expect(repeat).toHaveAttribute('aria-invalid', 'true')
    await expectScreen(page, 'account-password-repeat.png')
  })

  await test.step('a wrong current password', async () => {
    await changePassword(page, 'fake-pw-1', otherPassword())
    await expectToast(page, PASSWORD_WRONG)
    await expect(current).toHaveAttribute('aria-invalid', 'true')
    await expect(current).toHaveValue('')
    await expectScreen(page, 'account-password-wrong.png', [], { toasts: true })
    await closeToasts(page)
  })

  await test.step('the change', async () => {
    await changePassword(page, admin.password, otherPassword())
    const done = toast(page, /Password changed\. Your other (session has|\d+ sessions have) ended\./)
    await expect(done).toBeVisible()
    await expect(next).toHaveValue('')
    // How many sessions there were depends on the specs before this one.
    await expectScreen(page, 'account-password-changed.png', [done], { toasts: true })
  })

  await test.step('the other device is signed out, this one is not', async () => {
    await openSection(other, 'Clients')
    await expectLoginPage(other)
    await expectScreen(other, 'account-password-other-signed-out.png')
    await other.context().close()

    await openSection(page, 'Clients')
    await expect(page.getByText('No clients found.')).toBeVisible()
  })

  await test.step('only the new password logs in', async () => {
    await page.getByRole('button', { name: 'Log out of this session' }).click()
    await expectLoginPage(page)
    await sendLogin(page, admin.email, admin.password)
    await expect(toast(page, LOGIN_REFUSED)).toBeVisible(SLOW)
    await expect(page.getByLabel('Password', { exact: true })).toHaveValue('')
    await expectScreen(page, 'account-password-old-refused.png', [], { toasts: true })
    await closeToasts(page)
    await logIn(page, admin.email, otherPassword())
  })

  await test.step('the first password is put back', async () => {
    await openSettings(page)
    await changePassword(page, otherPassword(), admin.password)
    await expectToast(page, 'Password changed.')
    await page.context().close()
  })
})

test('a new email address is confirmed by its link', async ({ browser, page }) => {
  const device = await newDevice(browser)
  const form = emailForm(device)
  const email = form.getByLabel('New email address', { exact: true })
  const password = form.getByLabel('Current password', { exact: true })
  let before = 0

  await test.step('what is refused', async () => {
    await openSettings(device)
    await email.fill('not-an-address')
    await form.getByRole('button', { name: 'Send link' }).click()
    await expect(device.getByText('Enter a valid email address.')).toBeVisible()
    await expect(email).toHaveAttribute('aria-invalid', 'true')
    await expect(password).toHaveAttribute('aria-invalid', 'true')
    await expectScreen(device, 'account-email-invalid.png')

    await requestEmail(device, admin.email, admin.password)
    await expectToast(device, 'Enter a valid email address that is not your current one.')
    await expect(email).toHaveAttribute('aria-invalid', 'true')
    await expectScreen(device, 'account-email-same.png', [], { toasts: true })
    await closeToasts(device)

    await requestEmail(device, NEW_EMAIL, 'fake-pw-1')
    await expectToast(device, PASSWORD_WRONG)
    await expect(password).toHaveAttribute('aria-invalid', 'true')
    await expectScreen(device, 'account-email-wrong-password.png', [], { toasts: true })
    await closeToasts(device)
  })

  await test.step('the request sends a notice to the old address and a link to the new one', async () => {
    before = (await sentMails()).length
    await requestEmail(device, NEW_EMAIL, admin.password)
    await expectToast(device, `Check ${NEW_EMAIL} for a confirmation link.`)
    await expect(email).toHaveValue('')
    await expectScreen(device, 'account-email-requested.png', [], { toasts: true })

    await openLink(page, await mailedLink(NEW_EMAIL, before))
    const sent = (await sentMails())
      .slice(before)
      .filter(({ subject }) => subject === NOTICE_SUBJECT || subject === LINK_SUBJECT)
      .map(({ to, subject }) => ({ to, subject }))
    expect(sent).toEqual([
      { to: admin.email, subject: NOTICE_SUBJECT },
      { to: NEW_EMAIL, subject: LINK_SUBJECT }
    ])
  })

  await test.step('the link confirms only when its button is pressed', async () => {
    await expectScreen(page, 'account-email-confirm.png')
    await confirmLink(page)
    await expectScreen(page, 'account-email-confirmed.png')
    await page.getByRole('link', { name: 'Go to the login page' }).click()
    await expectLoginPage(page)
  })

  await test.step('the old session and the old address are gone', async () => {
    await openSection(device, 'Clients')
    await expectLoginPage(device)
    await sendLogin(device, admin.email, admin.password)
    await expect(toast(device, LOGIN_REFUSED)).toBeVisible(SLOW)
    await closeToasts(device)

    await logIn(device, NEW_EMAIL, admin.password)
    await expect(device.getByRole('banner').getByText(NEW_EMAIL)).toBeVisible()
    await expectScreen(device, 'account-email-new-login.png', [device.getByRole('main')])
  })

  await test.step('and back the same way', async () => {
    await openSettings(device)
    before = (await sentMails()).length
    await requestEmail(device, admin.email, admin.password)
    await expectToast(device, `Check ${admin.email} for a confirmation link.`)
    await openLink(page, await mailedLink(admin.email, before))
    await confirmLink(page)

    await openSection(device, 'Clients')
    await expectLoginPage(device)
    await logIn(device, admin.email, admin.password)
    await expect(device.getByRole('banner').getByText(admin.email)).toBeVisible()
    await device.context().close()
  })
})

test('a confirmation link with no token, or a dead one, says so', async ({ page }) => {
  const sentence = page.getByRole('main').getByText(LINK_INVALID)

  await page.goto('/confirm-email')
  await expect(sentence).toBeVisible()
  await expectToast(page, LINK_INVALID)
  await expect(page.getByRole('link', { name: 'Go to the login page' })).toBeVisible()
  await expectScreen(page, 'account-link-without-token.png', [], { toasts: true })

  await openLink(page, '/confirm-email?token=gone')
  await page.getByRole('button', { name: 'Confirm new email address' }).click()
  await expect(sentence).toBeVisible(SLOW)
  await expectToast(page, LINK_INVALID)
  await expect(page.getByRole('button', { name: 'Confirm new email address' })).toBeHidden()
  await expectScreen(page, 'account-link-dead.png', [], { toasts: true })
})

test('"Sign out everywhere" signs out every device', async ({ browser }) => {
  const page = await newDevice(browser)
  const other = await newDevice(browser)
  const button = page.getByRole('button', { name: 'Sign out everywhere' })
  const dialog = page.getByRole('alertdialog')

  await openSection(page, 'Clients')
  await expect(page.getByText('No clients found.')).toBeVisible()
  await button.click()
  await expect(dialog).toBeVisible()
  await expectScreen(page, 'account-sign-out-everywhere-dialog.png')
  await page.getByRole('button', { name: 'Cancel sign-out' }).click()
  await expect(dialog).toBeHidden()

  await button.click()
  await confirmDialog(page, 'Sign out everywhere')
  // `?signout=unconfirmed` would mean the logout service did not answer.
  await expectLoginPage(page)
  await expectScreen(page, 'account-signed-out-everywhere.png')

  await openSection(other, 'Clients')
  await expectLoginPage(other)

  await page.context().close()
  await other.context().close()
})
