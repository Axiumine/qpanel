# Security

> **Status (2026-12-22):** built and on `main`; nothing is deployed to a server yet. qPanel is a credential vault: it holds every
> password the agency needs to reach its clients' databases. Decisions: ADR-006 to ADR-010, ADR-015, ADR-016, ADR-020, ADR-035, ADR-039.

## What is protected

| Asset | Where it lives | Protection |
|---|---|---|
| Stored credentials (DB accounts, app DB users; SSH passwords, one-time secrets, private keys, passphrases, PINs, shared identities included; the credentials of a service) | `secret` table | AES-256-GCM envelope encryption in the service; plaintext only in `revealSecret`'s response |
| Master key (KEK) | file at `QPANEL_MASTER_KEY_PATH`, on the service host | file mode 0600; backed up apart from the database (ADR-024); never in git, env files or logs |
| Database backups | the backup host, plus an offsite copy | `age` to public recipients; no private key on that host (ADR-024) |
| Admin password | `admin.password_hash` | bcrypt, 14 rounds |
| Sessions | Redis | opaque tokens, stored as digests; TTLs; logout deletes them; every hash is signed (Ed25519): the key that writes, `SESSION_SIGNING_KEY`, is held by the two services that create a session, the two that only read hold the public key `SESSION_VERIFY_KEY`, and Redis holds neither (ADR-053) |
| Cookie-signing keys | Redis, wrapped by `KEYGRIP_KEK` | the wrapping key lives in `.env.shared` |
| Client data (names, addresses, VAT numbers, emails) | PostgreSQL, in clear | role separation, LAN only (ADR-016, ADR-020) |
| Audit trail | `audit_event` | the app role cannot update or delete it |

## Secret handling (ADR-007, ADR-010)

- Encrypt: fresh 256-bit data key, random 96-bit IV, AES-256-GCM, AAD = row id + purpose; the data key is
  wrapped by the KEK and stored with `key_version`.
- Decrypt only in `revealSecret(id)`: a mutation (never cached), rate-limited (about 30 per minute), and
  each call writes an `audit_event` `secret_revealed`. It also needs a password typed within the last ten minutes (a login counts):
  otherwise it answers `PASSWORD_REQUIRED` and reveals and audits nothing, the SPA asks for the password (`confirmPassword`, 10 a
  hour, a wrong one audited as `password_confirm_refused`) and asks again. A browser left unlocked, or a stolen access token, shows
  names and hosts and not a stored password (Phase 21; no TOTP, owner 2026-12-14).
- No list or detail query returns plaintext: they return `hasSecret` or a masked value.
- Plaintext never goes to logs, Sentry, error messages, GraphQL errors or the urql cache. The SPA keeps a
  revealed value in component state, hides it after 30 seconds, and drops it on unmount.
- Copying a stored password, alone or inside a connection output, is a reveal (ADR-035): the same call, audit row and
  rate limit. The value goes to the clipboard without being shown. qPanel does not empty the clipboard afterwards, so
  other programs and clipboard history tools can read it until something replaces it.
- A generated `ssh` command never carries a user name with `\` or `$`, the target's or a jump host's: OpenSSH expands some of them
  in a shell, so such a route goes by an alias of a `~/.ssh/config` block.
- The port knock of a server can be sent by the resource service (ADR-071): only the stored sequence to the stored host, 10 a minute,
  audited before the first packet.
- SSH access (ADR-039): each kind of SSH secret has a purpose of its own in the AAD, so a ciphertext moved to another
  field does not decrypt. Public keys and certificates are stored in clear and must be one OpenSSH key line, which a
  private key is not. The commands built for a user hold no secret.
- Each way to log in as an SSH user keeps a password and a one-time code secret of its own (ADR-043), a `secret` row
  each, deleted with the way. Moving them there rewrote no `secret` row: the purposes stay `ssh_user.password` and
  `ssh_user.otp`.
- Every secret that is created, replaced or removed leaves an `audit_event` row (`secret_created`, `secret_replaced`, `secret_removed`: the
  secret's id and its purpose, never a value), written by a trigger of the database (`qpanel-db-setup` 0.10.0, S-24), so a cascade that takes
  a secret with its owner is audited too. The address and the user agent of the caller are not known to the database and stay empty;
  `secret_revealed` (written by the service) carries them. **Before that release no change of a secret was audited.**
- A shared SSH identity (ADR-062) is one private key that opens every user linked to it: revealing or losing it reaches further
  than a user's own key. A host key is public and stored in clear.
- A credential of a service (ADR-063): the secret is required, written by the vault module in the row's transaction, and removed
  with its service. Its address is stored in clear, so the service and the database both refuse anything but `http`, `https`,
  `ftp`, `ftps` and `sftp`, and any user name or password in it.
- The domain expiry reminder (ADR-064) mails domain names, dates, registrar and auto-renew to the admin, and no secret.
- Rotation: a CLI re-wraps every data key under a new KEK and bumps `key_version`; the ciphertext is untouched.
- Losing the master key destroys every secret. It is backed up apart from the database, for a recipient of its own,
  and a quarterly drill proves the backup ([Backups](#backups-adr-024)).

## Authentication (ADR-006, ADR-008, ADR-009)

- One admin, no roles. First run needs the setup token printed at boot.
- Master key rotation: `master-key add-version`, restart the services, `master-key rewrap` (audited as `master_key_rewrapped`),
  `master-key retire <old>` once no secret uses it (`qpanel-db-setup` README). `add-version` assumes one operator at a time.
- Login rate-limited (ADR-049, which replaces the owner's 2026-11-27 numbers): 20 attempts per 15 minutes per client network
  (an IPv6 address counts as its /64); 10 **failed** logins an hour per email and network together; 300 failed logins an hour
  per email from every network. One host that knows the admin's email can lock out only itself. Failed logins are audited.
  Every limit lives in `RATE_LIMITS` (`qpanel-common/src/session/rateLimit.mts`).
- Keygrip key rotation, retirement and undo take effect without a restart (ADR-065): each service that reads the keys polls the set,
  keeps the last good keys when a read fails, and signs with a new key only 60 seconds after it was made. A new `KEYGRIP_KEK` needs
  restarts. Until then a retired key still verifies for up to one poll (10 seconds).
- Email change: current password, then a link to the new address then every session ends. The
  pending change is one row of PostgreSQL that holds the SHA-256 of the token, for 24 h. A new request replaces it, so only the
  newest link works. A link stops applying when the password or the address changed after the request (ADR-031, ADR-075).
- Password change ends every other session, and a login that was running with the old password.
- Logout ends the whole login, also when the browser's refresh cookie was already rotated.
- Open tabs share one refresh: the access token passes between the tabs of the origin over a `BroadcastChannel` and
  stays in memory (ADR-031).

## The service host (ADR-025)

- Each service, and the daily domain expiry reminder, runs as a system user of its own (ADR-066), which cannot write its
  code. Another user, `qpanel-deploy`, fetches and builds it; whoever controls that user controls what reads the master key
  at the next restart.
- Root runs the deploy and rotation scripts, and Node, from folders only root can write to, and runs, writes and removes
  nothing as itself in a folder the deploy user can write to.
- Env files are root's, mode 600, read by systemd. No script reads a value; each unit drops what its service does not
  read, and only the resource service's user may read the key folder (mode 700, checked by the preflight). The key commands
  run as that user.
- With Infisical (ADR-040, optional) a file may hold the machine identity's client secret instead of the secrets
  themselves. Whoever reads it reads every folder that identity may, and whoever administers the Infisical host can read
  and change what is kept there. The master key is never put there.
- With users of their own, a compromised service cannot signal, stop or read another. The units keep a user namespace each
  (`PrivateUsers=yes`) and Node keeps `--disable-sigusr1`, in the services and in the key commands, as a second wall: a
  compromised resource service shares its user with a key command while one runs. A deploy is refused while the master key
  ring has no backup as it is.
- Rotations: [`ops/rotate/README.md`](../ops/rotate/README.md). A master key rotation re-wraps data keys and does not
  protect a value already exposed: after a suspected leak, change the stored secrets at their sources.

## Backups (ADR-024, ADR-030)

- `ops/backup/backup.sh` pipes `pg_dump` into `age`: no plaintext file, and the host that makes a dump cannot open it.
  That host holds the password of `qpanel_<env>_backup`, which can change nothing but reads every row, client data in
  clear and the secrets as ciphertext: it is still cared for like a database host.
- The key ring is encrypted to a different recipient, kept offline in two places, never with the dumps
  ([`ops/backup/MASTER-KEY.md`](../ops/backup/MASTER-KEY.md)). Neither backup alone discloses a secret.
- `ops/backup/restore-drill.sh` restores a dump into a scratch database, compares the row counts with the dump and
  decrypts secrets with the backed-up ring; it prints names and counts only. The scratch database holds client data in
  clear until it is dropped.
- A recovery restores owners and privileges, so that `audit_event` stays append-only
  ([`ops/backup/README.md`](../ops/backup/README.md#recovering-an-environment)).

## Transport (ADR-016)

- Exposure: qPanel is reachable from the LAN only, never from the internet (ADR-020): no port forwarding, no
  public DNS name, no public proxy or tunnel.
- Browser to nginx: HTTPS only, `Secure` cookies, HSTS, CSP (Phase 11), on the LAN.
- Services to PostgreSQL and Redis: no TLS, on the owner's LAN. PostgreSQL authenticates with SCRAM, so no
  password crosses the wire; secrets cross it only as ciphertext. Client data and the Redis `AUTH` password
  cross it in clear. This is accepted only while every datastore and service stays on that LAN, which ADR-020 makes a rule.
  Whoever takes the Redis password can delete qPanel's keys (an outage: the admin logs in again) but cannot write a session:
  every session hash is signed, and one made by hand is refused (ADR-053). The ADR-016 text that says "read or delete" is
  corrected by it.

## Datastore isolation (ADR-015)

- Each environment has its own database, three roles and one Redis user; no password or key is shared.
- Services connect as `qpanel_<env>_app` (no DDL). Only `qpanel-db-setup` uses the migrator role. The nightly dump
  uses `qpanel_<env>_backup`: `SELECT` on the `qpanel` schema and nothing else (ADR-030).
- The Redis user can touch only keys and channels under its own prefix.

## Repository hygiene

- No developer machine holds an `INFISICAL_*` setting for the gates or the tests (ADR-057). The release's Qodana job logs in
  to Infisical with its own GitHub OIDC token as the project's read-only machine identity; its settings are on one step, a
  secret is never printed, and nothing fetched is written to disk.
- Never commit or print a secret-bearing file (`.env`, `.env.shared`, `.npmrc`, `.yarnrc.yml` with
  credentials, `*.pem`, the master key). The secret guard in `pre-commit` refuses them; nothing in CI looks for such a
  file, because semgrep's secret rules read only the code folders.
- No npm token on GitHub (ADR-013). CI runs on the owner's runners (ADR-014), with the exceptions of
  [`ci-and-hooks.md`](./ci-and-hooks.md).

## Accepted risks

What the design knowingly leaves, so that nobody reads a protection into it that is not there (S-42).

| Risk | Why it stays |
|---|---|
| The Redis `AUTH` password and the client data cross the LAN in clear (ADR-016) | The owner refused TLS to the datastores (2026-12-14). A Redis writer can delete keys (an outage) but cannot write a session: they are sealed (ADR-053) |
| A copied password stays on the clipboard until something replaces it | The SPA cannot empty a clipboard it does not own; clipboard history tools can read it (ADR-035) |
| A browser's password manager may offer to save what the admin types, or a revealed value | The SPA marks its fields so that managers ignore them and draws a stored value as dots without a password input, but a manager that ignores the hints can still store it |
| A CI job reaches the LAN and the runner host's services: a fork's once approved, and whatever a dependency runs (ADR-061), a Dependabot pull request's excepted (ADR-079) | The owner removed the runner's network guard (2026-12-21): it cost repeated failures, and the LAN already runs code against the production database. Approval of fork pull requests, Dependabot's 7-day wait and runners outside the LAN, and the logins of the services are what is left |
| OpenStreetMap learns what the datacenter map shows (ADR-078) | The browser loads tiles from `tile.openstreetmap.org`, which sees its public address, the areas viewed and the panel's origin as referrer (never a path); the resource service sends the text of a place search to `nominatim.openstreetmap.org`. Neither gets a client, a credential or a server name |
| Secret changes were not audited before `qpanel-db-setup` 0.10.0 | Nothing was deployed before it |
| Whoever holds `SESSION_SIGNING_KEY` can sign a session; whoever holds `KEYGRIP_KEK` can read the Keygrip keys | The env files of the public and the refresh service are as sensitive as the master key file; the resource and logout services hold only the public `SESSION_VERIFY_KEY` (the logout service holds the KEK to read its cookie, and that does not let it sign a session) |

## Open items

No TOTP two-factor login (refused by the owner, 2026-12-14). The claims and their evidence are in
[`assurance-case.md`](./assurance-case.md).
