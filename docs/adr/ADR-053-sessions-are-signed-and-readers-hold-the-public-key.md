# ADR-053 — Sessions are signed, and the services that only read hold the public key

**Status:** accepted · **Date:** 2026-12-14 · **Deciders:** Claude, under the owner's standing instruction to decide defaults; the owner corrects · **Plan:** Phase 18 · **Supersedes:** ADR-050 · **Superseded by:** —

## Context

ADR-050 sealed each session hash with an HMAC-SHA-256 whose key was derived from `KEYGRIP_KEK`. Written the same day and never released, it had two flaws that came out when the services were wired to it:

- **A shared secret gives every reader the power to write.** The logout service reads sessions to end them; the resource service reads them to authenticate. With an HMAC both would hold the key that forges a session. The logout service is the smallest and least valuable of the four, and a compromise of it would have been a forged admin session at the resource service, which reveals every stored credential. Today it holds nothing that writes a session.
- **The resource service does not hold `KEYGRIP_KEK` on purpose** (its unit unsets it, `ops/deploy/systemd`: it signs no cookie). The HMAC key would have forced it in.
- **The logout service does hold it** (it verifies the signed refresh cookie, which needs the Keygrip record). Any key derived from the KEK is therefore a key the logout service can compute: its compromise would still have been a forged admin session.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep the HMAC; give the resource service the KEK | One secret, nothing new to distribute | A reader that can forge, and the KEK in the most valuable service |
| An HMAC with its own secret, in all four | The KEK stays out of the resource service | Still a reader that can forge |
| Ed25519 with a key derived from the KEK | A reader cannot write unless it holds the KEK | The logout service holds the KEK, so it could still sign |
| Ed25519 with a secret of its own: sign with `SESSION_SIGNING_KEY`, verify with the public `SESSION_VERIFY_KEY` | A reader cannot write; the key is independent of the KEK and the master key; the public key is not a secret | Two more settings: one secret for two services, one plain text for the other two |
| Sessions in PostgreSQL | One store | A new table and a hot read path; a rewrite |

## Decision

The fourth option. Supersedes ADR-050; ADR-016's correction there stands.

- Both session hashes carry a field `sig`: an Ed25519 signature, 128 lower-case hex digits, over JSON of `["qpanel-session-signature-v1", <redis key>, <the other fields as sorted [name, value] pairs>]`. The Redis key is inside the message, so a valid hash copied under a token the attacker holds is refused, and so is a hash with one field changed, added or removed.
- The private key is `SESSION_SIGNING_KEY`: base64 of 32 random bytes (`openssl rand -base64 32`), the seed of an Ed25519 key, **independent of `KEYGRIP_KEK`, the master key and everything else**. Only the services that **write** a session hold it: the public service (login) and the refresh service (rotation). The units of the resource and logout services `UnsetEnvironment` it, as they do for what else they do not read.
- The services that only **read** a session, the resource and logout services, are given `SESSION_VERIFY_KEY`: the public key, base64 of its 32 bytes, **not a secret**. `qpanel-db-setup session-key public` prints it from `SESSION_SIGNING_KEY`. A boot of a writer that finds `SESSION_VERIFY_KEY` set and not equal to the public key of its signing key refuses to start, so a rotated signing key that was not carried to the readers is a loud failure, not a login screen that never lets anybody in.
- `qpanel-common` owns the mechanism (`session/sessionSignature`, `createKeyspace(prefix, signer | verifier)`). A `SigningKeyspace` is what `createSession` and `rotateSession` take, so a reader cannot be wired to write.
- A hash with no valid signature is a miss: `readAccessSession` answers `undefined`, `resolveRefreshSession` refuses as `missing`, a logout from a forged access hash ends nothing. The answer is the one an expired session gets.

What it does **not** cover, as in ADR-050: deleting (an outage), the other records of the keyspace (a pending email change), and the signing key: whoever holds it can sign a session, so the env files of the public and the refresh service are as sensitive as the master key file.

## Consequences

- **Easier:** the Redis password alone is no longer enough to become the admin, and a compromise of the logout or the resource service is no longer enough either. `docs/security.md` can say "read or delete" and be right.
- **Harder:** a change of `SESSION_SIGNING_KEY` ends every session and needs the new `SESSION_VERIFY_KEY` in `shared.env` (the boot check names it); two settings to make once per environment. Verifying an Ed25519 signature costs about fifty microseconds on every authenticated request.
- **Revisit when:** a service other than public and refresh has to create a session, or Redis is hosted by somebody else.

## Compliance

`createSessionVerifier` and `createSessionSigner` throw for a key that is not 32 bytes of canonical base64; no service imports `createSessionSigner` but the public and the refresh one (`rg createSessionSigner src` in each service); no service calls `hGetAll` on a session key by hand. The check of Phase 18: a session hash written with `HSET` into the test keyspace is refused by all four services.

## Notes

- 2026-12-14: ADR-050 was written and pushed with the HMAC design and superseded the same day, before any release.
- 2026-12-22: a pending email change is no longer in the keyspace (ADR-075).
