# ADR-072 — A password change leaves no session of the old password, and a signed-out change does not apply

**Status:** accepted · **Date:** 2026-12-22 · **Deciders:** owner (every open todo, wave 2 of the delivery); Claude for the details, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** —

Closes, for password changes, what ADR-031 left open.

## Context

ADR-031 leaves two windows: a change already running when "sign out everywhere" is pressed still applies, and when the second revocation of a
password change fails, a session opened in that moment can survive.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A version number on the admin row, checked by every session | Exact | Changes the session format in four services |
| Lock the admin table while the password changes, and check the caller's session before the commit | In the resource service alone | Logins and refreshes wait while a password change revokes |

## Decision

The second option, in the resource service only.

- The transaction of a password change first takes `LOCK TABLE qpanel.admin IN ACCESS EXCLUSIVE MODE`. A login stores its session and then
  reads the admin row again: it read either before the lock, and the revocation that follows ends its session, or after the commit, and it
  sees the new hash and ends its own session. So a failed second revocation leaves nothing of the old password.
- The last statement before `COMMIT` checks that the caller's access session still exists. If not (sign out everywhere, logout), the change
  rolls back and answers `UNAUTHENTICATED`.

## Consequences

- **Easier:** both windows are closed for a password change without touching the other services. A pending email-change link is still not
  cancelled by sign out everywhere: asking for one needs the password, and changing the password cancels it (ADR-031).
- **Harder:** logins, refreshes and `setupStatus` wait while a password change is in its revocation (milliseconds; bounded by the statement
  timeout of 15 seconds). The `COMMIT` itself is the window that remains.
- **Revisit when:** there is more than one admin, or the wait is noticed.

## Compliance

The resource service has a test for each window. A violation looks like a password change without the lock, or a change committed after the
session that asked for it ended.
