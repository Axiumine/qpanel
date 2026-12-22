# ADR-031 — Sessions and pending changes follow the credentials; open tabs share one refresh

**Status:** accepted · **Date:** 2026-11-29 · **Deciders:** Claude, under the owner's standing instruction to decide defaults; the owner corrects · **Plan:** Phase 12 · **Supersedes:** [009](./ADR-009-email-change-token-stored-as-a-digest.md), the stored value only · **Superseded by:** [075](./ADR-075-the-pending-email-change-is-kept-in-postgresql.md), where a pending email change is kept

## Context

The review of the shipped code found that things started with one set of credentials could outlive them:

- a pending email-change link still applied after the password was changed;
- a login or a refresh already running could survive a revocation, and a logout with an already rotated cookie ended
  nothing;
- two open tabs invalidated each other's access token, because a rotation ends the previous one, until the refresh
  limit signed the admin out.

## Options considered

For the two tabs:

| Option | Pros | Cons |
|---|---|---|
| The service keeps a replaced access token until it expires | Smallest change | A stolen access token survives the next refresh |
| One refresh at a time in the browser, the new token passed between tabs | One live access token per login stays true | The token travels between tabs; needs two browser APIs |

## Decision

- **Pending email change:** the Redis value holds the new address, and the address and password time of the `admin` row
  at the request. The confirmation compares them under the row lock and refuses, with its one answer, when either
  differs. One exception: the second click that finishes a half-done change (the row already has the new address, the
  password is unchanged). A value in the old shape is refused.
- **Login:** after creating the session it reads the `admin` row again, and ends the session when the address or the
  password changed meanwhile. A password change checks under the row lock that the password it verified is still
  current, and revokes the other sessions again after its commit.
- **Logout** ends the whole login of the cookie, also when that cookie was already rotated. A rotation whose session
  ended while it ran is refused.
- **Tabs** (the second option): the SPA runs one refresh at a time (Web Locks) and passes the new access token to the
  other tabs of its origin over a `BroadcastChannel`. The token stays in memory: no storage, URL, log or error report.
  A tab that dropped its token takes none from another. The service is unchanged.

## Consequences

- **Easier:** changing the password is what the notice mail says it is: it stops a change somebody else requested.
- **Harder:** a script running in the SPA's origin could listen for the token; it could already ask for one with the
  cookie. A browser without the two APIs behaves as before.
- **Left open:** a change already running when "sign out everywhere" is pressed still applies; if the second revocation
  of a password change fails, a session opened in that moment can survive (the failure is reported).
- **Revisit when:** a second client of these services appears, or the APIs prove unreliable in the admin's browser.

## Compliance

Tests in `qpanel-common`, public-authorization, the resource service and the SPA prove each rule. A violation looks
like: the access token in web storage; a pending link that applies after a password change; a logout that answers
success and leaves the rotated session alive.

## Notes

- 2026-12-22: [ADR-072](./ADR-072-a-password-change-leaves-no-session-of-the-old-password.md) closes, for password changes, what this record left open.
