# ADR-023 — The nginx edge: one origin, exact locations, a limit per endpoint, a strict CSP, the LAN only

**Status:** accepted · **Date:** 2026-11-28 · **Deciders:** Claude, under the owner's standing instruction to decide defaults; the owner corrects · **Plan:** — (Phase 11) · **Supersedes:** — · **Superseded by:** —

## Context

Phase 11 puts nginx in front of the SPA and the four services (ADR-004: ports 4141 to 4144). The pieces that decide how
safe qPanel is on the LAN sit there: nginx is the only place TLS exists (the services speak plain HTTP on loopback), it
is the only thing that can set `Secure` on the refresh cookie (`@axiumine/koa-utils` writes `secure: false` on purpose),
it is the first thing that sees a flood, and its logs are the first place a token could leak. qPanel is a credential
vault for one admin (ADR-007, ADR-008) and is never exposed to the internet (ADR-020); a LAN host can still sniff, scan
and guess. The design is the blueprint's `marketplace-nginx`, cut down to one host, one tier and no CDN. The
configuration is `nginx/`; this ADR records why it is shaped as it is.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| **Origin.** One host and port for the SPA and the four services | The `SameSite=Strict` refresh cookie travels with no CORS and no `SameSite=None`; the CSP's `connect-src` is `'self'`; one certificate | A path is the only thing that tells the services apart |
| **Origin.** A host per service | Services can be firewalled and limited by name | Cross-origin: CORS on four services and `SameSite=None` on the cookie, which breaks the CSRF argument of ADR-006 |
| **Locations.** `location =` exact paths, everything else is the SPA | A path no service named never reaches one; a POST to a page is a 405 | A trailing slash is not an endpoint |
| **Locations.** Prefix match on `/public-authorization` and so on | Tolerates a slash | Sends the services paths they never named, and puts rewrites in the picture |
| **Limits.** A zone per endpoint | A flood on one endpoint cannot starve the others (a refresh storm must not hold the login) | Four zones to tune |
| **Limits.** One zone for the whole host, or none | One number, or nothing to tune | One endpoint's flood locks the admin out of the rest; none leaves Node and bcrypt (14 rounds) as the first defence |
| **CSP style.** `style-src 'self' 'unsafe-inline'` | Radix's scroll lock injects a `<style>` element at runtime (`react-style-singleton`); this lets the "Sign out everywhere" confirmation work | The weaker half of a CSP |
| **CSP style.** A per-request nonce | Strict styles | nginx would have to write a fresh nonce into `index.html` on every request (`sub_filter`), and the library takes its nonce from a webpack global (`__webpack_nonce__`) that the Vite build would have to set from it: machinery for the weaker half of the policy |
| **LAN rule.** `allow` / `deny` | The usual directives | They run after the rewrite phase, so a `return` (the `:80` redirect, `robots.txt`, the 405 of an endpoint) answers a host outside the LAN anyway |
| **LAN rule.** A `geo` list and a server-level `if` with `return 403` | Nothing but the 403 is answered; one list to edit | An `if`, which is safe here because only `return` goes in it |
| **LAN rule.** A host firewall alone | Nothing reaches nginx | Not testable from this repository, and not a layer the suite can see |
| **Logs.** A whitelist `log_format` | A credential cannot be added by accident | A malformed request line is no longer echoed |
| **Logs.** `combined` with the secrets redacted | Familiar | Redaction must name each credential-bearing field; a new one leaks until someone remembers |

## Decision

**1. One origin, exact locations.** One `server_name`, one port 443. The SPA's build is served as static files (`/assets/`
immutable for a year, `index.html` `no-store`, a fallback to `index.html` for every other `GET`, source maps and dotfiles
refused). The four endpoints are `location =` blocks on the services' own paths (`/public-authorization`,
`/admin-authenticated-authorization`, `/admin-authenticated-resource`, `/logout`), each answering POST only: any other
method is a 405 with `Allow: POST` that never reaches a service and never spends a rate-limit zone. Apollo's
`csrfPrevention` stays the real guard against a cross-site POST; this is the net under it. The `Secure`, `HttpOnly` and
`SameSite=Strict` flags are set on every cookie by `proxy_cookie_flags ~`, the logout's clearing cookies and the Keygrip
signature included. `X-Forwarded-For` and `X-Real-IP` are set from `$remote_addr`, never appended to (the services read
the last entry with `TRUST_PROXY=1`). Nothing that carries a token is compressed, nothing is cached (`no-store`), and the
services are never asked to compress.

**2. A limit per endpoint, sitting above the services' own.** Each endpoint has a zone of its own, keyed on the socket
address (there is no CDN or second proxy):

| Endpoint | Sustained | Served at once | The service's own limit (`RATE_LIMITS`) |
|---|---|---|---|
| `/public-authorization` | 6 a minute | 10 | login 20 per 15 minutes per address and 50 an hour per email; setup 10 an hour |
| `/admin-authenticated-authorization` | 30 a minute | 20 | 20 a minute per token, 20 mints an hour per family |
| `/admin-authenticated-resource` | 120 a minute | 60 | `revealSecret` 30 a minute |
| `/logout` | 30 a minute | 10 | none |

Plus 32 concurrent connections per address, and 429 for both. The numbers sit above the services' in the window the
service counts in (the login zone lets about 100 requests through in 15 minutes, the service 20 logins), because the service
meters the identity that matters (the email, the token, the admin), writes the audit event and answers with its own
sentence, which the SPA shows; an edge limit that cut first would give the admin a generic refusal and leave no audit
row. The edge's job is the flood that never should reach Node and bcrypt: a script, a loop in a page, a scan. Sized for one
admin on a LAN with no traffic evidence: raise rather than lower on the first complaint. nginx sees a path and not an
operation, so `revealSecret`'s ceiling stays the service's and the resource zone is a runaway-loop ceiling.

**3. A strict CSP, with one loosening.** `default-src 'self'; img-src 'self' data:; frame-ancestors 'none'; base-uri
'none'; form-action 'self'; object-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self';
connect-src 'self'; manifest-src 'self'; upgrade-insecure-requests`. `script-src` is `'self'` alone: the build is one
`<script type="module" src>`, with no inline script, no eval and no nonce, and `'unsafe-inline'` or `'unsafe-eval'` never
goes there. `img-src` allows `data:` for a registrar's icon, which travels as a base64 data URL. `style-src` keeps
`'unsafe-inline'` because Radix's dialogs lock the scroll through `react-remove-scroll`, which injects a `<style>` element
at runtime; an attacker who can inject a style cannot run a script, which `script-src` bounds. The real build was loaded
under this policy in a browser with no violation. Also on every answer, error pages included: HSTS (one year, no
`preload`: a LAN name cannot be on the list), `nosniff`, `Referrer-Policy: no-referrer` (the email-change link carries its
token in the query string), COOP and CORP `same-origin`, a restrictive `Permissions-Policy`, `noindex`. `server_tokens off`.

**4. Body limits, and nothing spooled to disk.** `client_max_body_size` is 256k on the resource endpoint, the service's own
`BODY_LIMIT` (a registrar's icon, 128 KB of file, is about 171 KB of base64 inside the JSON; lower, nginx would answer 413
before the service's check and the upload would fail at a size nobody configured), and 16k on every other path.
`client_body_buffer_size` equals the limit in each place, so an accepted body, which may hold a password, is held in
memory and never written to `client_body_temp_path`; `proxy_max_temp_file_size 0` does the same for a response, which may
hold a revealed credential.

**5. An access-log whitelist, and the error-log caveat.** The `qpanel_access` format names time, client address, host,
method, path, protocol, status, size, user agent and timings, and nothing that carries a credential: no `Authorization`,
no cookie, no body, no referrer, no query string (the email-change link is `/confirm-email?token=<token>`, so the query is
replaced by `?[query]`). The client address is kept on purpose: this is one admin's tool and a login from an unexpected
host is what the log is read for. nginx's own error log cannot be templated: its request-scoped entries (a rate-limit hit,
a failed upstream) hold the request line, query string included, and the client address. It never holds a header or a
body; it runs at `warn`, never lower, and is kept short by rotation.

**6. LAN only, by `geo` and a `return 403`.** `conf.d/15-lan-only.conf` is the one list of who the LAN is (127.0.0.1, `::1`,
192.0.2.0/24), and a server-level `if ($qpanel_lan = 0) { return 403; }` is in the `:80` and the `:443` server. A
catch-all server refuses any other name or address at the TLS handshake (`ssl_reject_handshake`) and closes `:80` with 444.
TLS 1.2 and 1.3 only, session tickets off, HTTP/2.

## Consequences

- **Easier:** the cookie flags, the headers, the limits and the logs are proved by `nginx/test/run.sh` against the real
  configuration (nginx started under a throwaway prefix, four stand-in services, 335 assertions), in the root repo's
  `pre-push` and in CI as Gate 2. Each line that matters was removed in turn and the suite failed for it.
- **Harder:** a new endpoint, port or service is an edit in three places (`conf.d/10-upstreams.conf`, the vhost, the suite)
  and in the SPA's `endpointPaths.ts`, which the suite compares when the SPA is checked out. The edge adds a hop and a
  second place where a 429 can come from. Expired certificates are fatal (HSTS), so renewal needs a date in a calendar.
- **Harder:** the numbers are untested against real traffic, and the resource zone cannot tell `revealSecret` from a list.
- **Revisit when:** qPanel leaves the LAN (ADR-020; then a CDN or second proxy needs `real_ip`, and this ADR is reopened with
  ADR-016); a second admin or a second host exists; traffic shows a legitimate refusal; Radix drops its injected `<style>`
  or the build can carry a nonce (then `style-src` goes strict); the services move to other machines (the ports then need a
  firewall rule that admits only nginx's host).

## Compliance

`nginx/test/run.sh` is the check, run by the `pre-push` hook of the root repo and by Gate 2 of `gates.yml`. A violation
looks like: a response without the full header set or with a CSP that differs by one directive; a cookie without `Secure`;
an `X-Forwarded-For` that carries a client value; a log line holding a bearer token, a cookie, a body, a referrer or a
query string; a non-POST that reaches a service; a request from outside the LAN range that is not a 403; a body spooled to
disk; a `script-src` with `'unsafe-inline'`. A config change that adds a line also adds the assertion that fails if the
line is deleted.

## Notes

- 2026-11-28 — **Open for the owner**, each with a default in place that the owner corrects:
  - **The certificate source.** ADR-020 deferred it: a certificate for a LAN name, not one that needs the host to be
    reachable from the internet. `nginx/README.md` gives a private CA made with `openssl`, and ACME DNS-01 as the other
    way; neither is chosen here.
  - **The real LAN range.** `192.0.2.0/24`, the databases' subnet, is assumed in `conf.d/15-lan-only.conf`; the
    workstation's own range, or the admin's single address, goes there.
  - **The real `server_name`.** `qpanel.example.internal` is a placeholder, in two places of `sites-available/qpanel.conf`, and the
    same name goes in the certificate.
