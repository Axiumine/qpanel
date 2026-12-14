# ADR-050 — Sessions are sealed with a key that is not in Redis

**Status:** superseded by ADR-053 · **Date:** 2026-12-14 · **Deciders:** owner (no TLS to Redis, 2026-12-14); Claude for the mechanism, under the standing instruction to decide defaults · **Plan:** Phase 18 · **Supersedes:** — · **Superseded by:** ADR-053

## Context

A session is a Redis hash under `sha256("access:" + uuid)` (and one for the refresh token), with `adminId` in it. Nothing signed it. ADR-016
accepted a Redis link without TLS and wrote that a host on the LAN who took the Redis password could "read or delete" qPanel's keys. That
understates it: whoever has the password can also **write** a hash, pick a token, and send `Authorization: Bearer access:<their uuid>`: they are the
admin, and `revealSecret` returns every stored credential. The password crosses the LAN in clear at `AUTH`, and it is in the services' env files.
Digesting the token in the key name (so a dump lists no credential) protects nothing against a writer who makes up their own token.

The owner decided on 2026-12-14 not to put TLS on the Redis link. The hash has to prove that a qPanel service wrote it.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| TLS to Redis | Hides the password | Refused by the owner (ADR-016's reasons); a sniffer is one way in, a LAN host with the env file is another |
| Redis ACL per service, write only for the services that write | Less to build | The ACL password is the same secret that is in the clear on the wire; a service that writes sessions is the one that is attacked |
| A MAC over each session hash, key outside Redis | A hash made by hand is refused; no new infrastructure; checked on every read | A key to distribute; every session is invalid when it changes |
| Move sessions to PostgreSQL | One store | A new table, a hot read path, a rewrite of four services |

## Decision

The third option.

- Both session hashes (access and refresh) carry a field `mac`: HMAC-SHA-256, lower-case hex, over JSON of
  `["qpanel-session-mac-v1", <redis key>, <the other fields as sorted [name, value] pairs>]`. The Redis key is inside the seal, so a valid hash
  copied under a token the attacker holds is refused, and so is a hash with one field changed, added or removed.
- The key is HKDF-SHA-256 of `KEYGRIP_KEK`, no salt, `info` `qpanel/session-mac/v1`, 32 bytes. The four services already hold the KEK
  (it unwraps the Keygrip record) and Redis never sees it: no new secret to distribute, store or rotate. One more `info` gives another use its own key.
- `qpanel-common` owns the whole mechanism (`session/sessionMac`, `createKeyspace(prefix, macKey)`, `readSessionHash`). A service passes the key
  when it builds its keyspace and calls nothing else. `macKey` is a required argument, so a service cannot write unsealed sessions by mistake.
- A hash with no valid seal is a miss: `readAccessSession` answers `undefined`, `resolveRefreshSession` refuses as `missing`, a logout from a
  forged access hash ends nothing. The answer is the one an expired session gets, so a forger learns nothing.
- The seal is compared in constant time.

What it does **not** cover, on purpose:

- **Deleting.** A Redis writer can delete a session, a tombstone or a counter: an outage (the admin logs in again), not a forgery. The helpers that
  read a refresh hash only to decide what to delete (`logoutSession`, `retireAccessSession`) read it unsealed.
- **The other records.** A rate-limit counter can be reset (a delete), the setup token matters only before the first admin exists, and a pending
  email change is a record a writer could forge to change the admin's email address; that locks the admin out of the login (the password is
  still needed to get in) and the Phase 21 CLI recovers from it. Sealing it is a second, smaller change if the owner wants it.
- **The KEK.** Whoever holds the KEK holds the Keygrip keys and this one. A service's env file is therefore as sensitive as the master key file
  already is (`docs/secrets-and-auth-rules.md`).

## Consequences

- **Easier:** the Redis password alone is no longer enough to become the admin. `docs/security.md` can say "read or delete" and be right.
- **Harder:** a KEK change ends every session (it already meant seeding a new Keygrip record). The release that adds the seal ends every
  session minted before it: nothing is deployed yet, so the cost is nil today.
- **Revisit when:** a second Redis user can write sessions without holding the KEK (it cannot today: only the four services connect), or a
  hosted Redis is used.

## Compliance

`createKeyspace` throws for a key that is not 32 bytes; `writePair` in `qpanel-common` seals through `keys.signer`; no service calls `hGetAll` on a
session key by hand (`rg "hGetAll" src` in each service finds nothing that reads a session). The check of Phase 18: a session hash written with `HSET`
into the test Redis keyspace is refused by all four services.

## Notes

- 2026-12-14: written with Phase 18 of the fix plan. ADR-016 keeps its decision (no TLS); its impact statement is corrected here, and carries a note that says so.
