import { admin, setupToken } from '../support/stack.ts'
import { expect, expectDashboard, expectScreen, test } from '../support/test.ts'

test('the first-run setup creates the admin and signs it in', async ({ page }) => {
  // A fresh install: no session, then no admin, so the app ends on the setup page.
  await page.goto('/')
  await expect(page).toHaveURL(/\/setup$/)
  await expect(page.getByRole('button', { name: 'Save the admin account' })).toBeVisible()
  await expectScreen(page, 'setup-form.png')

  await page.getByLabel('Email', { exact: true }).fill(admin.email)
  await page.getByLabel('Password', { exact: true }).fill(admin.password)
  await page.getByLabel('Repeat the password', { exact: true }).fill(admin.password)
  await page.getByLabel('Setup token', { exact: true }).fill(setupToken())
  await page.getByRole('button', { name: 'Save the admin account' }).click()

  await expectDashboard(page)
  await expectScreen(page, 'dashboard.png')
})
