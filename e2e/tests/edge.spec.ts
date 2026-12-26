import type { BrowserContext } from '@playwright/test'

import { admin } from '../support/stack.ts'
import { expect, submitLogin, test, toast } from '../support/test.ts'

// What only the edge does, seen through the whole stack: the services speak plain HTTP and set no `Secure`, and the
// first limit on logins is nginx's (nginx/snippets/proxy-backend.conf, nginx/conf.d/20-rate-limit.conf).

const LOGIN = 'mutation ($email: String!, $password: String!) { loginAdmin(email: $email, password: $password) { accessToken } }'

/** The refresh cookie and its signature as the browser stored them, both hardened. Answers the cookie's value. */
const hardenedCookie = async (context: BrowserContext): Promise<string> => {
  const cookies = await context.cookies()

  for (const name of ['refresh_token', 'refresh_token.sig']) {
    const cookie = cookies.find((stored) => stored.name === name)
    expect(cookie, name).toMatchObject({ secure: true, httpOnly: true, sameSite: 'Strict' })
  }

  return cookies.find((stored) => stored.name === 'refresh_token')?.value ?? ''
}

test('the refresh cookie is Secure, HttpOnly and SameSite=Strict, at login and at refresh', async ({ page, context }) => {
  await page.goto('/login')
  await submitLogin(page)
  const atLogin = await hardenedCookie(context)

  // The access token lives in memory only, so a reload asks the refresh service for a new one, and a new cookie.
  const refreshed = page.waitForResponse((response) => new URL(response.url()).pathname === '/admin-authenticated-authorization')
  await page.reload()
  expect((await refreshed).status()).toBe(200)
  await expect(page.getByRole('button', { name: 'Log out of this session' })).toBeVisible()

  expect(await hardenedCookie(context)).not.toBe(atLogin)
})

test('the edge answers 429 to a flood of logins, and the form says so', async ({ page, request }) => {
  await page.goto('/login')
  await page.getByLabel('Email', { exact: true }).fill(admin.email)
  await page.getByLabel('Password', { exact: true }).fill(admin.password)

  // Not through the page, whose requests are held under the limit (support/pace.ts). Each with an address of its own, so
  // that the service's limit for one address stays out of the way.
  const flood = Array.from({ length: 16 }, (_, index) =>
    request.post('/public-authorization', {
      data: { query: LOGIN, variables: { email: `nobody-${index}@example.com`, password: 'fake-pw-1' } }
    })
  )

  // As soon as one is refused the allowance is spent: the right password, well within the service's own limits, is refused
  // too, so the refusal is nginx's.
  await Promise.any(
    flood.map(async (sent) => {
      if ((await sent).status() !== 429) throw new Error('served')
    })
  )
  await page.getByRole('button', { name: 'Login' }).click()
  await expect(toast(page, 'Too many attempts. Try again later.')).toBeVisible()
  await expect(page).toHaveURL(/\/login$/)

  const answers = await Promise.all(flood)
  const refused = answers.filter((answered) => answered.status() === 429)

  // 10 at once and one more, at the most, are let through (20-rate-limit.conf); the first-run setup has spent some.
  expect(refused.length).toBeGreaterThanOrEqual(5)
  expect(refused.length).toBeLessThan(answers.length)
  // nginx's own page: the services answer JSON.
  for (const answered of refused) expect(answered.headers()['content-type']).toContain('text/html')
})
