import type { BrowserContext } from '@playwright/test'

import { ORIGIN } from './stack.ts'

/** A token bucket: `burst` requests at once, then `perSecond` a second. */
const bucket = (burst: number, perSecond: number): (() => Promise<void>) => {
  let tokens = burst
  let at = Date.now()
  let queue = Promise.resolve()

  const take = async (): Promise<void> => {
    const now = Date.now()
    tokens = Math.min(burst, tokens + ((now - at) / 1000) * perSecond)
    at = now
    if (tokens < 1) {
      await new Promise((resolve) => setTimeout(resolve, ((1 - tokens) / perSecond) * 1000))
      tokens = 1
      at = Date.now()
    }
    tokens -= 1
  }

  return () => (queue = queue.then(take))
}

/**
 * The edge holds each endpoint to a rate, for one admin's hand (nginx/conf.d/20-rate-limit.conf), and a spec is far
 * faster than a hand. The browser is made to wait, a little under each of those rates, so no spec meets a 429. One
 * bucket for the whole worker, as nginx counts by address and not by browser context.
 */
const LIMITS: readonly (readonly [string, () => Promise<void>])[] = [
  ['/admin-authenticated-resource', bucket(40, 1.8)],
  ['/admin-authenticated-authorization', bucket(15, 0.45)],
  // The first-run setup runs in a worker of its own, before this one: its three requests count at nginx too.
  ['/public-authorization', bucket(7, 0.095)]
]

export const pace = async (context: BrowserContext): Promise<void> => {
  for (const [path, take] of LIMITS) {
    await context.route(`${ORIGIN}${path}`, async (route) => {
      await take()
      // The page may be gone by the time its turn comes.
      await route.continue().catch(() => undefined)
    })
  }
}
