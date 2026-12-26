import { expect, expectScreen, submitLogin, test } from '../support/test.ts'

test('the admin logs in and out', async ({ page }) => {
  await page.goto('/login')
  await expect(page.getByRole('button', { name: 'Login' })).toBeVisible()
  await expectScreen(page, 'login-form.png')

  await submitLogin(page)
  // The frame only, signed in as the admin: what the dashboard counts depends on the specs that ran before this one.
  await expectScreen(page, 'signed-in.png', [page.getByRole('main')])

  await page.getByRole('button', { name: 'Log out of this session' }).click()

  // `?signout=unconfirmed` would mean the logout service did not answer.
  await expect(page).toHaveURL(/\/login$/)
  await expect(page.getByRole('button', { name: 'Login' })).toBeVisible()
  await expectScreen(page, 'signed-out.png')

  // The session is gone for good: a protected page asks for a login again.
  await page.goto('/')
  await expect(page).toHaveURL(/\/login\?redirect=/)
})

test('a reload keeps the admin signed in', async ({ page }) => {
  // A page of its own, not the shared one: after a reload the header no longer names the admin, and every picture the
  // later specs take of the shared page would depend on whether this test had run in its worker.
  await page.goto('/login')
  await submitLogin(page)

  // The access token lives in memory only, so a reload asks the refresh service for a new one.
  const refreshed = page.waitForResponse((response) => new URL(response.url()).pathname === '/admin-authenticated-authorization')

  await page.reload()

  expect((await refreshed).status()).toBe(200)
  await expect(page.getByRole('button', { name: 'Log out of this session' })).toBeVisible()
})
