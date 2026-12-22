# Secrets and auth: the rules a change must keep

The credential-vault and session rules in short. Moved from the root `CLAUDE.md`; read it before you store, encrypt, reveal or log anything secret, or touch a token, a cookie or a session. The reasoning and the threat model are in `security.md`; the flow in `architecture.md`. Why: ADR-006, ADR-007, ADR-008, ADR-009, ADR-028, ADR-031, ADR-035.


Every stored password, API key or connection secret lives in the `secret` table and nowhere else.

- **Envelope encryption in the application**: AES-256-GCM per value, random 96-bit IV, a fresh data key
  per secret wrapped by the master key (KEK) read from the file at `QPANEL_MASTER_KEY_PATH`. AAD binds
  the ciphertext to its row id and purpose, so ciphertexts cannot be swapped between rows. Each row
  stores `key_version`, so the KEK can be rotated with a re-wrap script. Never use `pgcrypto`: the key
  would travel inside SQL.
- **No query returns plaintext except `revealSecret(id)`**, which is rate-limited and writes an
  `audit_event`. List and detail queries return `hasSecret` / masked values only.
- Plaintext never goes to logs, Sentry, error messages, GraphQL errors or the urql cache; the SPA keeps
  a revealed value in component state only and drops it on unmount.
- A row that owns secrets deletes them with itself, by a trigger, so a cascade leaves no ciphertext behind. The credentials of a
  service (`service_credential.secret`, ADR-063) and the shared SSH identities (`ssh_identity.*`, ADR-062) follow the same rules.
- Losing the master key destroys every secret. Its backup procedure is part of the production phase.

## Auth model (copied from the blueprint)

- Opaque tokens in Redis, not JWT. Access token in memory only, sent as `Authorization: Bearer access:<uuid>`,
  TTL 30–90 min. Refresh token in a signed httpOnly `SameSite=Strict` cookie (Keygrip, keys wrapped by
  `KEYGRIP_KEK`), one-shot rotation with a 10 s grace window; session cap 1 day, 30 with "remember me", and the cookie's `Max-Age` is what is left
  of that cap, set by our services over the fixed 90 days of `koa-utils`.
- A running service takes a change of the cookie keys in by itself (ADR-065): read them through the watched ring, never once at
  start. A new `KEYGRIP_KEK` needs restarts.
- No CSRF tokens: SameSite=Strict + Apollo `csrfPrevention` + POST-only GraphQL.
- First run: while the `admin` table is empty, the SPA shows a setup form (email + password). Setup also
  requires the one-time setup token the server prints at boot, so whoever reaches the URL first cannot
  claim the instance.
- Email change: current password → mail via SocketLabs (`@axiumine/koa-utils`) to the new address and a
  notice to the old one → token stored as SHA-256 in PostgreSQL (`email_change`), 24 h, one pending change at most → confirm → all sessions end.

