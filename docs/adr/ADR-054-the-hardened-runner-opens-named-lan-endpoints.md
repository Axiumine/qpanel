# ADR-054 — The hardened runner opens named LAN endpoints, one address and one port each

**Status:** superseded · **Date:** 2026-12-15 · **Deciders:** owner (2026-12-15, for the CLA repository's CI); Claude for the mechanism · **Plan:** — · **Supersedes:** — · **Superseded by:** [ADR-061](./ADR-061-the-runner-has-no-network-guard.md)

Amends ADR-051, whose guard blocks the whole LAN and the host's own services for every job of the hardened runner.

## Context

- The organisation runner was hardened on 2026-12-15 by `ops/runner/install.sh` (ADR-051): an nft egress guard keyed on the runner's uid refuses every LAN range and every service of the host, and the drop-in's `IPAddressDeny=` repeats the same ranges.
- The owner moved the label `cla-ci`, the CLA repository's CI, to that runner and decided to keep it there. The CLA jobs adapt themselves to the runner's rootless Docker. Two things of the guard stop them:
  1. Their tests connect to the owner's PostgreSQL server on the LAN, TCP port 5432: the LAN is refused with "No route to host".
  2. Their tests connect to `127.0.0.1:1` as "nothing listens" and expect "Connection refused"; the guard answers "No route to host" there too.
- The LAN addresses of the owner never live in the repository (ADR-044).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Leave the guard as it is and take `cla-ci` off this runner | The guard stays absolute | The owner decided to keep it here, and no other runner serves it |
| Open the LAN range, or the PostgreSQL server, to the runner | One line of configuration | Every job could reach every host of the range, or every port of the server: the point of ADR-051 is lost |
| Open one TCP endpoint: one address, one port | A job reaches exactly what CLA's tests need, and the rest of the LAN stays refused | One more setting, kept in step in two layers (the table and the unit's IP filter) |

## Decision

The third option.

1. `ALLOW_LAN_ENDPOINTS` in `/etc/qpanel-runner/guard.conf`, written by `install.sh --allow-lan-endpoint ADDR:PORT` (`[ADDR]:PORT` for IPv6, repeatable): a list of TCP endpoints. An endpoint is one unicast address and one port, never a range. An address of the host itself, a loopback or a multicast address is refused when the settings are read: a service of the host is `--allow-host-port`'s.
2. `guard.sh` renders one `accept` per endpoint (`ip daddr ADDR tcp dport PORT`), after the refusals of the host and of broadcast and multicast and before the refusal of the LAN. Everything else of that address, every other LAN host and the same port of another host stay refused with "No route to host".
3. The drop-in gets `IPAddressAllow=ADDR` (the addresses come from `guard.sh allow-addrs`, one parser for both layers), because an address of `IPAddressAllow=` beats `IPAddressDeny=` and systemd's filter knows no ports. The table keeps the endpoint to its port, and it alone covers the containers, whose traffic leaves outside the unit.
4. Loopback port 1 is the existing `--allow-host-port 1`: nothing listens there, so the port only changes the answer from "No route to host" to "Connection refused". No new mechanism.
5. `install.sh` loads the settings of its run into the table at once (`guard.sh up`, one nft transaction, no unit restarted): `systemctl enable --now` does nothing for the guard unit while it is active, so before this ADR a change of setting waited for the next boot.
6. `prove-isolation.sh --allow-lan-endpoint ADDR:PORT` proves from a job that the endpoint is open and that the same address on other ports is refused.
7. The address is the owner's and never committed: only the flag, a placeholder and the documentation range of the tests.

## Consequences

- **Easier:** the CLA repository's CI runs on the hardened runner; a later endpoint is one more flag.
- **Harder:** the allowance is the runner user's, not a repository's: every job of this runner can open a connection to that port. PostgreSQL's own login (role, `pg_hba.conf`) is the only thing between such a job and the data, so CLA's role holds only what CLA's tests need.
- **Revisit when:** the CLA jobs get a runner of their own, or the PostgreSQL server moves or is reached another way.

## Compliance

`guard.sh check` prints `open, LAN endpoints:` with the endpoints and nothing else; `nft list chain inet qpanel_runner_guard output` shows one `LAN endpoint allowed on purpose` rule per endpoint, each with one `tcp dport`; `prove-isolation.sh --allow-lan-endpoint ADDR:PORT` passes. A violation: an endpoint rule with no `tcp dport`, an address in `ALLOW_LAN_ENDPOINTS` that is not one the owner named, or a range of ports. `scripts/runner-selftest.sh` loads the real rules into a throw-away network namespace and tries all of it.

## Notes

- 2026-12-15: written with the change. The owner applies it on the machine with `sudo` (ops/runner/README.md, "A LAN endpoint for another repository's CI"); until then the runner's guard is the one of ADR-051.
- 2026-12-21: since 2026-12-17 the rules are in the chain `runner_egress`; the chain `output` only jumps there for the runner's uids, so that
  the kernel's own packets are never filtered. The command of Compliance that lists the endpoint rules is now
  `nft list chain inet qpanel_runner_guard runner_egress`. The decision does not change.
