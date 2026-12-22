# ADR-065 — The services reload the Keygrip keys while running

**Status:** accepted · **Date:** 2026-12-21 · **Deciders:** owner (the todo of 2026-11-27, and the parallel delivery of 2026-12-21); Claude for the details, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** —

Amends ADR-025, which restarts logout, refresh and public in that order after every change of the cookie keys.

## Context

A service read the Keygrip keys when it started, so a rotation was three restarts in a known order, a few seconds without each, and a state
half applied when one failed. ADR-025 names keys reloaded without a restart as what would reopen it.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Restart, as before | Nothing to build | The interruptions and the half applied state |
| Redis publish and subscribe | A change arrives at once | A missed message leaves a service behind with nothing to show it; a second connection per service |
| Each service polls the record | Self-healing; the holders say who has what | A change takes up to one poll |

## Decision

The third option, in `qpanel-common` (`watchKeygrip`), used by the three services that read the keys.

- Each polls the record every 10 seconds (`KEYGRIP_POLL_MS`) and takes a new version in. A read that fails keeps the last good keys and is
  reported, without key material.
- A new key verifies as soon as a service reads it and signs 60 seconds after it was made (`KEYGRIP_SIGN_DELAY_MS`), so services that poll at
  different moments never refuse each other's cookies. A key brought back by `keygrip undo` is not held back: it signs as soon as a service reads it.
- Each records the version it holds under `keygrip-holders`, which `keygrip status` lists.
- A change is a compare-and-set on the version: a claim key per version (`SET NX EX 60`), the record read again, one `HSET`. No `MULTI`, no
  Lua, one key per command. A command stalled for more than 60 seconds between that read and its write is the one gap, accepted.
- `ops/rotate/keygrip.sh` restarts nothing after `rotate`, `retire` and `undo`: it refuses them while a service is down or behind, and waits
  until every service holds the new version. A new `KEYGRIP_KEK` comes from the environment and still needs the three restarts.

## Consequences

- **Easier:** a rotation interrupts nobody and ends with proof that every service has it; a KEK can be changed.
- **Harder:** a retired key verifies for up to one poll; each service holds a Redis read every 10 seconds; a key set wrapped under a KEK a
  service does not have shows as a repeated error, not as a failed start, until that service restarts.
- **Revisit when:** a retirement has to take effect at once.

## Compliance

`qpanel-common`'s tests cover the watcher and the compare-and-set; `scripts/rotate-selftest.sh` covers that no change restarts a service, that
a service behind refuses the next one, and the KEK procedure. A violation looks like a service that reads the keys once, or a change of the
set made with a command over two keys.

## Notes

- 2026-12-21: no rotation has run against a real environment.
