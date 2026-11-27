# Security

> **Status (2026-11-27):** target design; the controls below are built in Phases 2–11. qPanel is a
> credential vault: it holds every password the agency needs to reach its clients' databases. Decisions:
> ADR-006 to ADR-010, ADR-015, ADR-016, ADR-020.

## What is protected

| Asset | Where it lives | Protection |
|---|---|---|
| Stored credentials (DB accounts, app DB users) | `secret` table | AES-256-GCM envelope encryption in the service; plaintext only in `revealSecret`'s response |
| Master key (KEK) | file at `QPANEL_MASTER_KEY_PATH`, on the service host | file mode 0600; backed up apart from the database (Phase 11); never in git, env files or logs |
| Admin password | `admin.password_hash` | bcrypt, 14 rounds |
| Sessions | Redis | opaque tokens, stored as digests; TTLs; logout deletes them |
| Cookie-signing keys | Redis, wrapped by `KEYGRIP_KEK` | the wrapping key lives in `.env.shared` |
| Client data (names, addresses, VAT numbers, emails) | PostgreSQL, in clear | role separation, LAN only (ADR-016, ADR-020) |
| Audit trail | `audit_event` | the app role cannot update or delete it |

## Secret handling (ADR-007, ADR-010)

- Encrypt: fresh 256-bit data key, random 96-bit IV, AES-256-GCM, AAD = row id + purpose; the data key is
  wrapped by the KEK and stored with `key_version`.
- Decrypt only in `revealSecret(id)`: a mutation (never cached), rate-limited (about 30 per minute), and
  each call writes an `audit_event` `secret_revealed`.
- No list or detail query returns plaintext: they return `hasSecret` or a masked value.
- Plaintext never goes to logs, Sentry, error messages, GraphQL errors or the urql cache. The SPA keeps a
  revealed value in component state, hides it after 30 seconds, and drops it on unmount.
- Rotation: a CLI re-wraps every data key under a new KEK and bumps `key_version`; the ciphertext is untouched.
- Losing the master key destroys every secret. Its backup and restore drill are part of Phase 11.

## Authentication (ADR-006, ADR-008, ADR-009)

- One admin, no roles. First run needs the setup token printed at boot.
- Master key rotation: `master-key add-version`, restart the services, `master-key rewrap` (audited as `master_key_rewrapped`),
  `master-key retire <old>` once no secret uses it (`qpanel-db-setup` README). `add-version` assumes one operator at a time.
- Login rate-limited per IP (20 per 15 minutes) and per email (50 per hour), owner 2026-11-27; failed logins are audited.
  Every limit lives in `RATE_LIMITS` (`qpanel-common/src/session/rateLimit.mts`).
- Keygrip key rotation takes effect after every service restarts (owner, 2026-11-27); rotation without restarts is a todo.
- Email change: current password, then a link to the new address (token stored as SHA-256, 24 h), then
  every session ends.
- Password change ends every other session.

## Transport (ADR-016)

- Exposure: qPanel is reachable from the LAN only, never from the internet (ADR-020): no port forwarding, no
  public DNS name, no public proxy or tunnel.
- Browser to nginx: HTTPS only, `Secure` cookies, HSTS, CSP (Phase 11), on the LAN.
- Services to PostgreSQL and Redis: no TLS, on the owner's LAN. PostgreSQL authenticates with SCRAM, so no
  password crosses the wire; secrets cross it only as ciphertext. Client data and the Redis `AUTH` password
  cross it in clear. This is accepted only while every datastore and service stays on that LAN, which ADR-020 makes a rule.

## Datastore isolation (ADR-015)

- Each environment has its own database, two roles and one Redis user; no password or key is shared.
- Services connect as `qpanel_<env>_app` (no DDL). Only `qpanel-db-setup` uses the migrator role.
- The Redis user can touch only keys and channels under its own prefix.

## Repository hygiene

- Never commit, print or read a secret-bearing file (`.env`, `.env.shared`, `.npmrc`, `.yarnrc.yml` with
  credentials, `*.pem`, the master key). The secret guard in `pre-commit` and in CI refuses them.
- No npm token on GitHub (ADR-013); CI runs only on the owner's runners (ADR-014).

## Open items

Tracked in the project todos: optional TOTP two-factor login, a server-side admin password reset CLI,
re-asking the password before a reveal after a period of inactivity.
