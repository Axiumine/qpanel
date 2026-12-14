# ADR-049 — Login limits count failures, per email and network

**Status:** accepted · **Date:** 2026-12-14 · **Deciders:** Claude, under the owner's standing instruction to decide defaults; the owner corrects · **Plan:** Phase 16 · **Supersedes:** — · **Superseded by:** —

## Context

The admin signs in with an email and a password, and there is exactly one admin. The login was limited by two counters, both
counted before the password was looked at: 20 attempts per 15 minutes per client address (`loginIp`) and 50 attempts per hour per
email address (`loginEmail`), the second one shared by every caller. The comment on `loginEmail` called the ceiling high on purpose,
and it is the problem: anyone on the LAN who knows the admin's email can send 50 wrong passwords and keep the login refused for
everyone, the admin included, for the rest of the hour, and again the hour after. There is no second admin and no unlock.

Two more facts shape the fix. An IPv6 client is handed a whole /64, so a counter per full address gives a host as many counters as it
likes. And bcrypt at 14 rounds is the real defence against guessing: 50 guesses an hour are hopeless either way, so the limit
exists to cap the work a caller can ask for, not to be the lock.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep the two counters, raise `loginEmail` | Nothing to build | A higher ceiling is still a lever: the lock-out takes longer, not impossible |
| Count failures only, per email, for everyone | A typing admin is never refused by a stranger's successful logins | One host still spends the allowance for everyone |
| Count failures only, per email **and network**, and a slow ceiling per email | One host can lock only its own network out; many hosts together are still capped | Three counters; the read and the write are two steps |
| Lock the account after N failures, with an unlock by mail | Standard practice | One admin, and a mail that may itself be what is unreachable; a lock is the lever again |

## Decision

The third option.

- `loginIp` stays: **every** attempt, per client network, counted before bcrypt. It caps the work one host can ask for.
- `loginFailure` (new): 10 **failed** logins an hour per email and network together (`pairIdentity(email, networkIdentity(address))`).
  Read before bcrypt, counted after the password was wrong. A host that keeps failing refuses itself, and nobody else.
- `loginGlobal` (new): 300 **failed** logins an hour per email, from every network together. A ceiling a typing admin never
  reaches, so it is not a lever in practice: it bounds distributed guessing. It is keyed on the email, so that made-up
  addresses sprayed at the login never spend the admin's allowance.
- `networkIdentity` writes an IPv4 address as it is, an IPv6 address as its /64, and an IPv4-mapped IPv6 address as the IPv4 one.
  The same masking goes into nginx's limit zones (Phase 20).
- A successful login clears the failures of its own email and network (`clearRateLimit`).
- `loginEmail` stays one release, deprecated, and goes with the next `qpanel-common` release.
- The server-side CLI of Phase 21 clears the counters of a given email and address, and resets the password: the one way out of
  a lock-out that the limits do allow, a distributed attack of 300 failures that is.

The read-then-count order is not atomic: requests that arrive together all read the same count. That is the price of counting only
failures, and `loginIp`, which counts every attempt before bcrypt, is what bounds the work a burst can cause.

## Consequences

- **Easier:** one LAN host that knows the admin's email can no longer keep the admin out. A forgotten password costs the admin
  nothing but their own typing.
- **Harder:** three Redis keys per failed login, each with a TTL of the window; the services read two counters before bcrypt and write two
  after a failure. A distributed attack from 30 networks can still reach the global ceiling, and then the CLI is the way out.
- **Revisit when:** the numbers prove wrong in use (the audit log's `login_failed` rows say how often a real admin fails), or a second
  account exists.

## Compliance

`RATE_LIMITS` in `qpanel-common` holds the numbers and its tests pin them. `loginAdmin` in `qpanel-public-authorization` calls
`assertUnderRateLimit` for `loginIp`, `assertBelowRateLimit` for `loginFailure` and `loginGlobal` before the password, and
`recordRateLimitHit` for both after a failure. A violation is a counter keyed on the email alone, counted before the password check.

## Notes

- 2026-12-14: written with Phase 16 of the fix plan, before the services adopt it (Phase 17).
