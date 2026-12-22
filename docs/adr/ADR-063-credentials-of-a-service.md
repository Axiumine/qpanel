# ADR-063 — A service keeps the credentials that reach it

**Status:** accepted · **Date:** 2026-12-21 · **Deciders:** owner (the parallel delivery of 2026-12-21); Claude for the details, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

qPanel keeps the secrets of databases and of SSH. What reaches a service (a hosting control panel, an SFTP or FTP login, an API key) had no
place, so it ended in a note, in clear, or outside qPanel. Every stored password belongs in the vault (ADR-007).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| The service's notes | Nothing to build | Passwords in clear, in every list answer |
| A vault of free entries, linked to nothing | Takes anything | Nothing says which service an entry reaches; deleting a service leaves its secrets |
| Credentials owned by a service | Found where they are used; they go with the service | A credential shared by two services is stored twice |

## Decision

The third option. `service_credential`: a kind (`control_panel`, `sftp`, `ftp`, `api_key`, `other`), a label unique on the service, an
optional address, user name and notes, and a secret that is always there. The secret is a `secret` row with the purpose
`service_credential.secret`, written only by the vault module, in the same transaction as the row, and returned by `revealSecret` alone. A
deleted service, subdomain or domain takes its credentials and their secrets.

The address is at most 2048 characters, `http`, `https`, `ftp`, `ftps` or `sftp`, with no user name or password in it: it is stored and
read in clear (the web app shows it as text to copy). The service refuses anything else; a constraint of the database refuses another
scheme or a user name in it again, but does not limit the length.

## Consequences

- **Easier:** the way into a service is on the service, and no password needs a note.
- **Harder:** qPanel holds more that is worth stealing; what stands between an admin session and all of it is that a reveal asks for a
  password typed in the last 10 minutes, is rate-limited and writes an audit row.
- **Revisit when:** one credential serves many services.

## Compliance

The migration's tests prove each refusal and the deletion of the secret. The resource service's tests cover that no answer holds a plaintext.
A violation looks like a password in `url`, `username` or `notes` by design of a feature, or a credential whose secret outlives it.

## Notes
