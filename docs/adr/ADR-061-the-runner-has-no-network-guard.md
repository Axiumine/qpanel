# ADR-061 — The hardened runner has no network guard

**Status:** accepted · **Date:** 2026-12-21 · **Deciders:** owner; Claude for the mechanism, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** [ADR-054](./ADR-054-the-hardened-runner-opens-named-lan-endpoints.md); [ADR-051](./ADR-051-public-repositories-run-only-on-hardened-runners.md) in part (the egress guard of item 1, the LAN and loopback checks of item 5) · **Superseded by:** [ADR-114](./ADR-114-ci-runs-on-runner4-a-server-of-its-own.md) in part (the network guard of the CI runner)

## Context

- ADR-051 gave the hardened runner an nftables egress guard keyed on the runner's uid, and the unit's `IPAddressDeny=`: a job reached
  the Internet only. ADR-054 opened single LAN endpoints in it.
- The guard cost repeated failures and lost time: jobs and tests stopped by it, the machine's IPv6 neighbour discovery broken by one
  of its rules (2026-12-17), a runner that did not start without it, and one more option for every LAN service a job needed.
- The owner's LAN already runs code against the production database: keeping CI jobs off the LAN protected little next to that.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep the guard, open endpoints as they are needed | A poisoned job reaches the Internet only | The failures and the lost time go on |
| Keep the guard for the host's services only | The host's loopback stays closed | Still a table, a unit and an order of start to keep working |
| Remove every network protection, keep the rest of the hardening | Nothing of the network to maintain or to debug | A job reaches the LAN and the host's services |

## Decision

The third option, by the owner (2026-12-21).

1. Gone: the nft table `inet qpanel_runner_guard`, `guard.sh`, `qpanel-runner-guard.service`, `guard.conf`, the drop-in's
   `IPAddressAllow=`, `IPAddressDeny=` and its `Requires=` and `After=` on the guard, the network checks of `prove-isolation.sh`.
2. Kept: the unprivileged runner user outside the `docker` group, rootless Docker, the file system restrictions, `job-completed.sh`,
   `stop-leftovers.sh`, and the refusal to start while the user is in a root-equivalent group, now an `ExecStartPre=` of the drop-in.
3. `install.sh install` removes the guard from a host that has it: it rewrites the drop-in of every runner unit that has one, reloads,
   and only then stops the guard unit, which those runners required. No runner is restarted for it.
4. The installer accepts and ignores the guard's old options, and its `rollback` never brings any part of the guard back.

## Consequences

- **Easier:** no network setting on a runner host; a job that needs a LAN service just connects.
- **Harder:** ⚠️ a job reaches the LAN and the host's own services (PostgreSQL, Redis and whatever else listens). That includes the
  jobs of public repositories once a pull request is approved, Dependabot's, and anything a dependency or a merged change runs. What
  stands in the way is the approval of pull requests (ADR-051 item 3), the login of each service (role, `pg_hba.conf`, ACL), and for
  files the hardening that stays. A reviewer who approves a pull request approves code that can talk to the LAN.
- **Not a network guard, and kept:** the rootless daemon's `DISABLE_HOST_LOOPBACK`, so a container still cannot reach the host's
  `127.0.0.1` through `10.0.2.2`, and the unit's `RestrictAddressFamilies=`.
- **Revisit when:** a job of a stranger reaches a service of the LAN it should not, or CI moves to a machine of its own outside that
  LAN.

## Compliance

The drop-in of a runner unit holds no `IPAddress` line and no `qpanel-runner-guard`; `nft list table inet qpanel_runner_guard` finds
no table; `ops/runner/install.sh status` warns of no guard. `scripts/runner-selftest.sh` checks the files and the order of the removal.

## Notes

- 2026-12-21: written with the change. The owner applies it on the machine with `sudo` (ops/runner/README.md, "No network guard").
