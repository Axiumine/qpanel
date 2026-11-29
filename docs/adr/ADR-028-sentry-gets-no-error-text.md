# ADR-028 — Errors go to Sentry without any text

**Status:** accepted · **Date:** 2026-11-28 · **Deciders:** Claude, under the owner's standing instruction to decide defaults; the owner corrects · **Plan:** Phase 11 · **Supersedes:** — · **Superseded by:** —

## Context

The plan asks for Sentry with secret scrubbing. qPanel is a credential vault, and Sentry is outside it. `qpanel-common`'s
scrubber removes what has a name or a shape it knows (tokens, cookies, keys, headers, request data). A stored password
inside a driver's or a library's message has neither, so no scrubber can promise to remove it.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Send messages, scrubbed | Easier debugging | A bare secret in a message leaves the instance |
| Send the kind of failure and where, no text | Nothing a library says can leave | Harder debugging: the message stays in no log either |
| No Sentry | Nothing leaves at all | No error reporting; the plan asks for it |

## Decision

The second.

- Sentry is off unless a `DSN` (services) or `VITE_SENTRY_DSN` (SPA) is set. Without one nothing changes.
- An event carries the error's class and its stack frames. No exception message, message, extra data, breadcrumb,
  request data, user, tracing or replay. The services remove them before `qpanel-common`'s scrubber runs; the SPA
  builds the event it sends from a list of allowed fields.
- Only unexpected errors are sent, from the one place each service already logs them. A refused request is not an error.
- An uncaught error prints one line (name and code), the events are flushed for at most 2 seconds and the process
  exits 1, with a `DSN` or without. The SDK prints nothing of its own.
- The browser talks to its own origin only: the SPA sends events to `/sentry-tunnel`, and nginx forwards them to the
  Sentry ingest address the owner configures, without cookies, `Authorization`, `Referer` or the client's address. The
  CSP keeps `connect-src 'self'`. Without the nginx configuration the path forwards nothing.

## Consequences

- **Easier:** the rule "plaintext never reaches Sentry" holds whatever a library puts in a message.
- **Harder:** a report says what failed and where, not why; reproduce it to learn more.
- **Revisit when:** reports prove unusable. A message could then be allowed per error class that qPanel itself throws,
  never for one a library throws.

## Compliance

Each service and the SPA have a test in which an error carrying made-up secret text produces an event without it. A
service that sends a message, or a CSP that names a Sentry host, breaks this decision.

## Notes

`withholdText` is copied in the four services (`TODO(common)`): it moves into `qpanel-common` at a later release.
