# nginx: qPanel's edge

The one nginx in front of qPanel: TLS, the `Secure` flag on the refresh cookie, security headers, rate limits and one
origin for the SPA and the four GraphQL services. A folder of the root repo, not a submodule (ADR-001): it has no package
and no gates but its own suite ([`test/`](./test/run.sh)) and the secret guard.

qPanel is **LAN only** (ADR-020). Nothing here is written for the internet, and nothing here makes it safe there:
there is no port forwarding to this host, no public DNS name for it and no tunnel in front of it. The edge still
terminates TLS and limits requests, because a host of the LAN can sniff or guess.

```
browser ── HTTPS :443 ──► nginx ─┬─ /                                  static build of qpanel-admin (SPA fallback to index.html)
   (LAN hosts only)              ├─ = /public-authorization            127.0.0.1:4141  setup, login, confirm email
                                 ├─ = /admin-authenticated-authorization  127.0.0.1:4142  refresh
                                 ├─ = /admin-authenticated-resource       127.0.0.1:4143  every domain query and mutation
                                 ├─ = /logout                          127.0.0.1:4144  logout
                                 └─ = /sentry-tunnel (optional)        Sentry's ingest over TLS, off until configured
```

The path of each endpoint is the service's own `ENDPOINT` constant and the SPA's `DEFAULT_ENDPOINTS`
(`qpanel-admin/src/api/endpointPaths.ts`); no rewrite is involved and none may be added. The suite compares the two when
the SPA is checked out beside this folder.

## What is in it

| File | Level | What it is for |
|---|---|---|
| `nginx.conf` | main | Replaces the distribution's file: process settings, `mime.types`, then `conf.d/*.conf` and `sites-enabled/*.conf`. So the file the suite starts is the file a host runs. |
| `conf.d/00-hardening.conf` | http | `server_tokens off`, slow-request timeouts, header ceilings, and `client_body_buffer_size 16k` so a request body never reaches the disk. |
| `conf.d/05-logging.conf` | http | The `qpanel_access` format (a whitelist with no `Authorization`, cookie, body, referrer or query string) and which requests are refused so that no error log can hold a query. |
| `conf.d/10-upstreams.conf` | http | The four services, one `upstream` each, with a keepalive pool. |
| `conf.d/15-lan-only.conf` | http | **Who the LAN is** (`geo`). The one list to edit. |
| `conf.d/17-client-network.conf` | http | `$qpanel_client_net`, the key of every zone: an IPv4 address as it is, an IPv6 address as its /64 (S-15). |
| `conf.d/20-rate-limit.conf` | http | The `limit_req` / `limit_conn` zones, one per endpoint, and the 429 status. |
| `conf.d/30-tls.conf` | http | Protocols, the ECDHE AEAD cipher list (S-30), session cache, and the catch-all server that refuses any name or address that is not ours. |
| `snippets/lan-only.conf` | server | `if ($qpanel_lan = 0) { return 403; }`, at the top of every server block. |
| `snippets/tls-certificate.conf` | server | The certificate and key paths: the only host-specific TLS values. |
| `snippets/proxy-backend.conf` | server | **The `Secure` rewrite** (`proxy_cookie_flags`), the forwarded-address headers, timeouts, no temp files for responses. |
| `snippets/security-headers.conf` | server / location | HSTS, CSP, `nosniff`, `no-referrer`, COOP / CORP, Permissions-Policy, `noindex`. |
| `snippets/graphql-endpoint.conf` | location | What the four endpoints share: POST only (405 with `Allow`), `no-store`, no compression, the error log. |
| `snippets/sentry-tunnel.conf.example` | server | The optional `/sentry-tunnel` ("Error reports"). Not installed under this name: nothing includes it. |
| `sites-available/qpanel.conf` | vhost | The `:80` redirect and the `:443` server: static files, the four endpoints, the SPA fallback. |
| `test/` | not installed | The suite: stand-in services, the real configuration under a throwaway prefix, 480-odd assertions. |

## Install (Debian 13, nginx 1.26 or later)

nginx 1.25.1 is the floor (`http2 on`); `proxy_cookie_flags` and `ssl_reject_handshake` need 1.19.4. Run from this
folder, as a user who can use `sudo`. The package's service may start with its stock site: this replaces it.

```sh
sudo apt install nginx
sudo cp /etc/nginx/nginx.conf /etc/nginx/nginx.conf.dist
sudo install -m 644 nginx.conf /etc/nginx/nginx.conf
sudo install -d /etc/nginx/conf.d /etc/nginx/snippets /etc/nginx/sites-available /etc/nginx/sites-enabled
sudo install -d -m 700 /etc/nginx/certs
sudo rm -f /etc/nginx/sites-enabled/default /etc/nginx/conf.d/default.conf
sudo install -m 644 conf.d/*.conf /etc/nginx/conf.d/
sudo install -m 644 snippets/*.conf /etc/nginx/snippets/
sudo install -m 644 sites-available/qpanel.conf /etc/nginx/sites-available/
sudo ln -sf /etc/nginx/sites-available/qpanel.conf /etc/nginx/sites-enabled/qpanel.conf
```

Then, before the first start, the four things that are host-specific:

1. **The name.** `server_name qpanel.example.internal` appears twice in `sites-available/qpanel.conf`. Use the name the LAN's DNS
   gives the host, and the same name in the certificate. A browser that asks for any other name, or for the bare address,
   is refused at the TLS handshake by the catch-all: that is the symptom of a wrong name.
2. **The certificate**, at the two paths of `snippets/tls-certificate.conf` (see below).
3. **The LAN**, in `conf.d/15-lan-only.conf`: the shipped range is the subnet of the owner's servers. Add the workstation's,
   or narrow it to the admin's own address. Everything else gets a 403.
4. **The SPA**: `root` in the vhost is `/srv/qpanel-admin/dist`, a link that
   [`ops/deploy/deploy.sh`](../ops/deploy/README.md) moves to each release's build; do not create it by hand. The build is
   served as it is, with the four endpoint variables (`VITE_GRAPHQL_ENDPOINT_*`) left unset so the app uses the
   same-origin defaults.

And in each of the four services' env files, `TRUST_PROXY=1`, so a service reads the client address from
`X-Forwarded-For` (the services keep the last entry, which is the one nginx wrote). Without it every service sees nginx's
own address, and the per-address rate limits meter the whole LAN as one client.

```sh
sudo nginx -t && sudo systemctl reload nginx     # after every change
```

⚠️ A **reload** keeps the rate-limit counters (a zone of the same name and size is reused); a **restart** resets them.
That is also how to clear a lock-out while testing.

⚠️ The services listen on `127.0.0.1` unless `HOST` says otherwise (S-07), and nginx on the same host reaches them there.
A host firewall that admits only loopback (or only nginx's host, if they move to other machines) is the second line: a
service reached around nginx has none of the edge's limits and headers.

## Certificate

ADR-020 leaves the source open: a certificate for a LAN name, not one that needs the host to be reachable from the
internet (so no HTTP-01 challenge). Two ways that fit:

- **A private CA.** Make a CA once, keep its key off this host, import its certificate into the admin's browser (and the
  OS trust store), and issue the host's certificate with the name as a subject alternative name. A browser that does not
  trust the CA refuses the page, which HSTS makes final.
- **ACME DNS-01** for a name under a domain the owner controls, with the LAN's DNS answering that name with the host's
  private address. The challenge needs a DNS API, not the host's reachability.

A minimal private CA with `openssl` (run on a machine that is not this host, keep `qpanel-ca.key` there):

```sh
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
  -subj '/CN=qPanel LAN CA' -keyout qpanel-ca.key -out qpanel-ca.crt
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
  -subj '/CN=qpanel.example.internal' -keyout qpanel.key -out qpanel.csr
printf 'subjectAltName=DNS:qpanel.example.internal\nbasicConstraints=CA:FALSE\nextendedKeyUsage=serverAuth\n' > san.ext
openssl x509 -req -in qpanel.csr -CA qpanel-ca.crt -CAkey qpanel-ca.key -CAcreateserial \
  -days 397 -sha256 -extfile san.ext -out qpanel.crt
```

`qpanel.crt` (add the CA's certificate after it if the browser needs the chain) and `qpanel.key` go to
`/etc/nginx/certs/`, mode 600, owned by root. ⚠️ **HSTS means an expired certificate locks the browser out with no
button to click through**: put the expiry in the calendar, and renew before it. Nothing in this repository ever holds a
certificate or a key (`*.pem` and `*.key` are ignored, and the secret guard refuses them).

## Rate limits

Zone names are counters: one zone per endpoint, so a stuffing run against the login cannot spend the allowance of the
refresh that keeps the session alive. Every number sits above the service's own ceiling (`RATE_LIMITS` in qpanel-common), so
on an ordinary day the service answers first, with its own sentence; this layer is what keeps a flood from reaching Node.

| Endpoint | Zone | Sustained | Served at once | Service's own ceiling |
|---|---|---|---|---|
| `/public-authorization` | `qpanel_auth` | 6 a minute | 10 | login 20 per 15 min per network, 10 failures per hour per email and network, 300 per email (ADR-049); setup 10 per hour |
| `/admin-authenticated-authorization` | `qpanel_refresh` | 30 a minute | 20 | 20 a minute per token |
| `/admin-authenticated-resource` | `qpanel_resource` | 120 a minute | 60 | `revealSecret` 30 a minute |
| `/logout` | `qpanel_logout` | 30 a minute | 10 | none |
| `/sentry-tunnel` (when on) | `qpanel_sentry` | 30 a minute | 10 | none: Sentry's own quota |
| every connection | `qpanel_conn` | 32 concurrent per network | | |

An answer over the limit is a `429` (the SPA reads it as "too many attempts" whichever layer said it). Non-POST requests
are answered `405` before they reach a zone, so they spend nothing.

nginx sees a path, not an operation: `revealSecret` travels on `/admin-authenticated-resource` with every other query, so
its 30 a minute stay the service's, and the resource zone is a runaway-loop ceiling for one admin. No traffic evidence
stands behind these numbers; raise rather than lower on the first complaint.

## Body limits

| Path | `client_max_body_size` | Why |
|---|---|---|
| `/admin-authenticated-resource` | 256k | The service's `BODY_LIMIT`: a registrar's icon (128 KB of file) travels as about 171 KB of base64 inside the JSON. Lower, and nginx answers 413 before the service's own check. |
| `/sentry-tunnel` (when on) | 64k | A report is class names and stack frames, a few kilobytes. |
| everything else | 16k | A login is a few hundred bytes. |

`client_body_buffer_size` equals the limit in both places, so an accepted body is held in memory and never written to the
disk (the bodies carry passwords). The suite asserts that nginx logged no "buffered to a temporary file" warning.

## Headers

Every answer, error pages included (`always`), carries: `Strict-Transport-Security` (one year, no `preload`, a LAN name
cannot be on the list), `X-Content-Type-Options`, `Referrer-Policy: no-referrer`, COOP and CORP `same-origin`,
`Permissions-Policy`, `X-Robots-Tag` and:

```
default-src 'self'; img-src 'self' data: https://tile.openstreetmap.org; frame-ancestors 'none'; base-uri 'none'; form-action 'self'; object-src 'none';
script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; manifest-src 'self'; upgrade-insecure-requests
```

- `script-src 'self'` is all Vite's build needs: one `<script type="module" src="/assets/...">`, no inline script, no
  eval, no nonce. Never add `'unsafe-inline'` or `'unsafe-eval'` to it.
- `img-src data:` is a registrar's icon, which is a base64 data URL.
- `img-src https://tile.openstreetmap.org` is the tiles of the datacenter map (ADR-078). The page stays `no-referrer`; the map puts
  `referrerpolicy="origin"` on its tiles alone, because OpenStreetMap refuses a tile asked without one.
- `style-src 'unsafe-inline'` is the one loosening: Radix's dialogs lock the page's scroll through
  `react-remove-scroll`, which injects a `<style>` element at runtime, and "Sign out everywhere"'s confirmation is one.
- `connect-src 'self'`: the four endpoints are same-origin on purpose (a cross-origin API would need
  `SameSite=None` on the refresh cookie and CORS on every service).

The four endpoints add `Cache-Control: no-store` (the upstream's own is dropped, so there is one), and never compress
(BREACH: the bodies carry a token or a revealed credential). nginx also empties `Accept-Encoding` towards the services, so
none of them is ever asked to compress.

## Cookies

`proxy_cookie_flags ~ secure httponly samesite=strict` in `snippets/proxy-backend.conf` is the only thing that sets
`Secure` on the refresh cookie and on its Keygrip signature: `@axiumine/koa-utils` writes `secure: false` on purpose, a
service on loopback cannot know it is behind TLS. `~` is the empty regex, so it matches every cookie, `refresh_token.sig`
and the ones that clear them on logout included. Deleting the line downgrades every session and nothing fails: the suite's
"Cookies" section is the only thing that notices, and its stand-ins deliberately send the cookies unflagged.

## Error reports (the Sentry tunnel)

Optional and off by default (ADR-028). The SPA sends a report only when its build has `VITE_SENTRY_DSN`, and sends it to
`POST /sentry-tunnel` on the panel's own origin, so the CSP keeps `connect-src 'self'`. Without the snippet below there is
no such location: a POST there is a 405 and nothing leaves the host.

To turn it on, take the DSN `https://<key>@<host>/<project id>` and, from this folder:

```sh
sudo install -m 644 snippets/sentry-tunnel.conf.example /etc/nginx/snippets/sentry-tunnel.conf
sudoedit /etc/nginx/snippets/sentry-tunnel.conf    # the three lines marked FILL
sudo nginx -t && sudo systemctl reload nginx
```

| Value | What |
|---|---|
| `resolver` | the DNS server this host uses; the ingest name is looked up per report (cached 5 minutes), never at start |
| `$qpanel_sentry_host` | the DSN's host, e.g. `o000000.ingest.de.sentry.io` |
| `$qpanel_sentry_project` | the number at the end of the DSN |

`nginx -t` refuses the file while the resolver is not filled in. To turn the tunnel off, remove
`/etc/nginx/snippets/sentry-tunnel.conf` and reload. Updating the edge never writes that file (the install step copies
`snippets/*.conf` of this folder, and it is not one of them): after a change to the example, compare the two by hand.

What is forwarded is the report's body, to `https://<host>/api/<project id>/envelope/` and nowhere else, with the
certificate checked against the system's authorities. Not forwarded: every header of the client's request (cookie,
`Authorization`, `Referer`, `Origin`, user agent) and its address; a report with a query string is refused. The ingest
sees this host's address. Its answer cannot set a cookie or replace a security header on the panel's origin. The host
needs outbound HTTPS to the ingest.

## Logs

| File | Format | Holds |
|---|---|---|
| `/var/log/nginx/qpanel.access.log` | `qpanel_access` | time, client address, host, `METHOD /path?[query] HTTP/x`, status, bytes, user agent, timings |
| `/var/log/nginx/default.access.log`, `access.log` | `qpanel_access` | what the catch-all and an unnamed server saw |
| `/var/log/nginx/qpanel.error.log` | nginx's own | at `warn`, **the proxied endpoints only**: limit hits, upstream failures |
| `/var/log/nginx/error.log` | nginx's own | at `warn`: start-up, reload, workers |

The access log never names `Authorization`, a cookie, a body, a referrer or a query string: the email-change link is
`/confirm-email?token=<256-bit token>`, so the query is replaced by `?[query]`. The client address is logged on purpose:
this is one admin's tool on a LAN, and a login attempt from an unexpected host is what the log is read for.

⚠️ **The error log is not templatable**: nginx writes each entry itself, and an entry about a request holds its request
line, query string included, and its `Referer`. So that a token can never be in one:

- both of the panel's servers have `error_log /dev/null`: no entry about the confirmation page, a static file or the
  redirect off `:80` is written anywhere. To debug a static answer (a permission on the build), read the status in the
  access log, or turn a log on for the moment and delete it afterwards;
- the proxied endpoints turn it back on (`snippets/graphql-endpoint.conf`), and a request for one of them with a query
  string, in its address or in its `Referer`, is a `400` before the body limit, the rate limits and the upstream
  (`$qpanel_unloggable`, `conf.d/05-logging.conf`). The panel sends neither. **A new proxied location goes into that
  pattern and includes that snippet**; the suite reads the virtual host's locations and fails until it does.

An entry never holds a header other than the host and the referrer, nor a body. Keep the logs short-lived all the same
(the `rotate` count in Debian's `/etc/logrotate.d/nginx`), and never set `error_log` to `info` or `debug`.

## Testing it, before it reaches a host

```sh
nginx/test/run.sh                                  # a native nginx, run as you, on high ports
NGINX_BIN=/path/to/nginx nginx/test/run.sh         # a binary of your choice
NGINX_TEST_ENGINE=docker nginx/test/run.sh         # the pinned official image (what CI does)
```

The native engine finds its nginx in this order, and the first that exists wins:

1. `NGINX_BIN`, when set (a value that is not an executable file is an error, never a silent fallback);
2. `nginx` on the `PATH`;
3. **Debian's own package, fetched without root** (`test/fetch-nginx.sh`): `apt-get download nginx` into a new folder,
   `dpkg-deb -x` into another, and the tree moved into `${XDG_CACHE_HOME:-~/.cache}/qpanel/nginx/<version>/`. Nothing is
   installed, no service is registered and nothing outside that cache is written. `apt-get download` checks the package
   against the signed index of the configured archive, as an install does. The first run needs the network and takes a
   couple of seconds; every later run reuses the cache (keyed on the version apt would install) and needs none. It needs
   `apt-get`, `apt-cache` and `dpkg-deb`, so a machine that is not Debian-like must install nginx or set `NGINX_BIN`.

The suite copies the real files into a `mktemp -d` tree, changing only what a host may differ in (the FHS paths, the
listen ports, the services' ports +20000 so a developer's running services are not hit, a throwaway certificate), checks
that no original path is left, and then: `nginx -t` with no warning of any kind; contract checks on the files (the ports,
the log format's fields, the CSP, the limits); and, against four stand-in services, what comes out of the socket:

- each path reaches the service it names, and every method but POST is a 405 that reaches none;
- every answer, error pages included, carries the full header set, the CSP compared directive by directive;
- the cookies come back `Secure`, `HttpOnly` and `SameSite=Strict`, with the stand-ins sending them unflagged;
- `X-Forwarded-For` and `X-Real-IP` are the socket address whatever the client sent, and the bearer token and the cookie
  arrive intact;
- bodies over the limit are 413, and none is written to the disk;
- a host outside the LAN range gets a 403 on both ports, on a page, on `robots.txt` and on an endpoint;
- another name, or the bare address, is refused at the handshake; `:80` redirects with the query kept;
- TLS 1.2 and 1.3, HTTP/2; no compression on the endpoints (with `gzip on` at http level, so `gzip off` is what stops it);
- each zone, on a fresh nginx: served up to its burst, then 429, and the other zones untouched;
- the Sentry tunnel off (nothing is forwarded), not filled in (`nginx -t` refuses it) and on, against a stand-in ingest
  over TLS (`test/fake-ingest.conf`): the body arrives at the project's path with nothing else of the client's request,
  the answer sets nothing on the panel's origin, and an untrusted certificate ends the request;
- markers planted in a bearer token, a cookie, a body, a query string and a referrer are in no log file, also when the
  request fails: a service that is down, a spent rate limit, a spent connection limit on the confirmation page, a
  missing `index.html`, a body too large (on `:80` too), a refused or missing file. No error log entry holds a query.

Nothing is installed on the machine and nothing is written to the repository; the one thing kept between runs is the cache of a
fetched nginx. ⚠️ This proves the **configuration**: the
certificate is a throwaway and every service is a stub.

- **No nginx and none to fetch, no suite.** A run that cannot get an nginx fails with exit 127: CI calls
  `nginx/test/run.sh` and a gate that steps aside when it cannot run is not a gate. The workspace rule is no
  Docker on a developer machine, so the container is never the default; it is opt-in (`NGINX_TEST_ENGINE`), and CI sets it.
- **CI** (`.github/workflows/gates.yml`, step "Gate 2") runs it on the self-hosted runners in
  `nginx:1.30.8-alpine@sha256:…`, the digest written in `test/run.sh`. Dependabot cannot see that line: raise the pin by
  hand, and run the suite against the new image first. The runners need Docker and network access for `apk add`.
- **Adding a line to the configuration means adding the assertion that fails if it is deleted.** The suite was checked
  that way: each of the lines that matter was removed in turn, and the suite failed for every one but a redirect built from
  `$host` instead of `$server_name`, which is the same value for a single name.

## Things that are easy to get wrong

- **`add_header` does not merge across levels.** A location with even one `add_header` drops the whole inherited set, so it
  includes `snippets/security-headers.conf` again, and so does every `if` block that adds one.
- **The CSP is one physical line.** A `\` continuation inside the quoted string embeds a line feed, and nginx drops the
  header silently while everything else keeps working.
- **`location =` is an exact match.** `/logout/` or `/public-authorization/x` is not an endpoint: it falls to the SPA, and a
  POST there is a 405. A rewrite or a prefix match here would send paths the services never named to them.
- **`allow` / `deny` runs after `return`.** `return` is a rewrite-phase directive; the access phase comes later, so a
  `deny all` does not stop a location that returns. That is why the LAN rule is a server-level `if` and `return 403`.
- **`proxy_cookie_flags` is inherited only when a lower level declares none.** Include `proxy-backend.conf` once, at
  server level, never inside a location.
- **A `limit_req_zone` name is the counter.** Two locations naming one zone share one budget per client network.
- **A zone is keyed on `$qpanel_client_net`, never on `$binary_remote_addr`.** An IPv6 host owns a whole /64; the full address would give it
  as many counters as it likes. The suite checks that no zone uses the binary address and that every shape of an IPv6 address gets the key of its /64.
- **`X-Forwarded-For` is set, never appended to.** `$proxy_add_x_forwarded_for` would forward a value the client wrote.
- **A second `keepalive_timeout` at the same level** is `[emerg] directive is duplicate`; it lives in `nginx.conf` only.
- **Never add `proxy_ignore_headers Set-Cookie`, a `proxy_cache`, or a `combined` access log.**

## Known gaps

- The certificate source is open (ADR-020 defers it): the private CA above is a default, not a decision.
- No `real_ip`: there is no CDN or second proxy, so `$remote_addr` is the client. Put one in front and every zone and the
  LAN rule would count that proxy as the client until `set_real_ip_from` says otherwise.
- OCSP stapling is off: a private CA has no responder.
- Any unknown `GET` path is `index.html` with a 200 (the SPA's router answers 404 itself), `/favicon.ico` included.
- The services' `/health` is not proxied: a probe reaches a service on its own port, not through the edge.
- Source maps (`dist/assets/*.map`) are refused; to debug the build, serve them from somewhere behind authentication.
