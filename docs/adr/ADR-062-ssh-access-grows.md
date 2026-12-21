# ADR-062 — SSH access grows: more addresses, host keys, shared identities, GSSAPI and host-based logins

**Status:** accepted · **Date:** 2026-12-21 · **Deciders:** owner (the parallel delivery of 2026-12-21); Claude for the details, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** —

Amends ADR-039 and ADR-043: what they say about SSH access holds, and these four things are added.

## Context

ADR-039 gives a server one SSH address, keeps a user's keys on the user, records no host key and knows three authentication methods. It
names the four things that would reopen it, and all four arrived: a server answers on more than one address, the identity of a server must be
checkable, one key opens many users, and `gssapi-with-mic` and `hostbased` logins appear.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Free text in the server's notes | No new table | Nothing can be built from it, and a shared key is still stored once per user |
| A list of addresses replacing `ssh_access.host` | One place for every address | Every reader of the endpoint changes; "the main one" becomes a rule instead of a column |
| More addresses beside the main one, host keys per server, identities linked to users | Nothing that exists changes meaning; a shared key is one secret, changed in one place | Four new tables |

## Decision

The third option.

- **Addresses** (`ssh_address`): at most 8 more per server, ordered, each with a label unique on the server, a host and a port held to the
  rules of the endpoint. `ssh_access.host` stays the main one. The list is set as a whole (`setSshAddresses`), and goes with the endpoint.
- **Host keys** (`ssh_host_key`): per server, endpoint or not; one line `<type> <base64>`, at most 2048 characters, the type named inside the
  key equal to the declared one, no comment, the same key once. A host key is public, so it is no `secret` row. The API returns its
  `SHA256:` fingerprint, and the browser builds `known_hosts` lines, `[host]:port` when the port is not 22.
- **Identities** (`ssh_identity`, linked through `ssh_user_identity`): a key with no user, with the fields and the rules of a user's key, its
  label unique among all identities, at most 16 per user. Its private key, passphrase and PIN are `secret` rows with purposes of their own
  (`ssh_identity.*`), deleted with it. One that a user still has cannot be deleted.
- **`gssapi-with-mic` and `hostbased`** are methods a way to log in may name. Nothing is stored for them: the ticket and the host's own key
  live outside qPanel. Each method but `publickey` appears at most once in a way.

## Consequences

- **Easier:** every address and the expected host key are on the server's page; a shared key is rotated once.
- **Harder:** one identity's private key opens every user that has it, so revealing or losing it reaches further than a user's own key; a
  stale host key makes `ssh` refuse until it is updated here.
- **Revisit when:** an identity needs a history of rotations, or host keys should be collected from the servers instead of pasted.

## Compliance

The migrations hold the constraints and the triggers that delete secrets, and their tests prove each refusal. The resource service's tests
cover the limits and that no answer but `revealSecret` holds a plaintext. A violation looks like a private key outside `secret`, a host key
with a comment, or an identity deleted while a user has it.

## Notes
