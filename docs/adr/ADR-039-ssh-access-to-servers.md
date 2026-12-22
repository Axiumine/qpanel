# ADR-039 — A server keeps how it is reached over SSH, with many users and their secrets

**Status:** accepted · **Date:** 2026-11-30 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** ADR-043, in part (a user's password, one-time secret and notes)

## Context

A server (ADR-038) was a name and notes. The agency reaches its servers over SSH in many ways: a password alone, a key
or a security key (passkey) alone, several factors in a fixed order, a port that opens only after a knock, a jump
through another host, and more than one user per server. The owner asked for all of these combinations, and for several
users. Every secret must stay in the vault (ADR-007).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Free text on the server for the way in | No new table | Secrets end up in notes, in clear; nothing can be built from it |
| One user per server with one authentication method | Small | Not what the owner asked |
| Tables for the endpoint, the users and their keys; ways to log in as ordered lists | Says every combination; secrets encrypted; commands can be built | Three new tables and a page |
| A shared library of keys, linked to users | A key used on many servers is stored once | Deletion and rotation rules to design; not asked |

## Decision

The third option.

- **Endpoint** (`ssh_access`, at most one per server): host, port (22), a knock sequence of up to 16 ordered
  `port/protocol` pairs, an optional closing sequence, pause between knocks and time the port stays open, and optionally
  the SSH user of another server it is reached through. A route never passes a server twice; the service holds a
  PostgreSQL advisory lock while it checks and writes, since no constraint can see a loop. A user or a server a route
  passes through cannot be deleted.
- **Users** (`ssh_user`, many per server): a name, unique there case included, and the ways to log in. Each way is an
  ordered list of `publickey`, `password` and `keyboard-interactive`, as in sshd's `AuthenticationMethods`; any one way
  is enough. Up to 8 ways of up to 4 steps. A user may store a password and a one-time code secret.
- **Keys** (`ssh_key`, many per user): a key file, a FIDO2 security key, or a certified key; a label, the public key and
  certificate in clear, where the file is on the admin's machine, and optionally the private key, passphrase and PIN.
  Only a certified key has a certificate, only a security key a PIN.
- **Secrets**: password, one-time secret, private key, passphrase and PIN are `secret` rows with a purpose of their own,
  revealed only by `revealSecret` (rate-limited, audited). A private key can only be pasted into the private key field: a
  public key and a certificate must be one OpenSSH key line.
- **Commands**: the web app builds, in the browser (`qpanel-common` `connection/ssh`), the knock of each host, `ssh` for
  each way to log in (`-p`, `-i`, `PreferredAuthentications`, `-J`) and an `~/.ssh/config` block. No command holds a
  secret.

## Consequences

- **Easier:** how to get into a server is on its page, ready to paste.
- **Harder:** qPanel now holds private keys, the most powerful secrets it stores; losing control of the admin session
  exposes shell access, within the reveal rate limit. A key shared by several users or servers is stored once for each.
  `-J` and `ProxyJump` cannot pass a knock or an identity to a host in the middle: the config block says what to knock,
  and the config entries carry each host's identity.
- **Revisit when:** keys are shared across many servers; the browser should send the knock itself (fwknop); host key
  fingerprints must be recorded; a server needs more than one address; `gssapi` or `hostbased` logins appear.

## Compliance

The migration holds the constraints and the triggers that delete secrets, and its tests prove each refusal. The resource
service's tests cover that no answer but `revealSecret` holds a plaintext, that a loop of jumps is refused, and that a
refused write leaves nothing behind. A violation looks like a secret in a column other than `secret`, a command that
carries a password, or a route that passes a server twice.

## Notes

- 2026-12-21: [ADR-062](./ADR-062-ssh-access-grows.md) adds more addresses, host keys, shared identities, `gssapi-with-mic` and `hostbased`.
- 2026-12-22: [ADR-071](./ADR-071-the-resource-service-can-send-the-port-knock.md) lets the resource service send the knock.
