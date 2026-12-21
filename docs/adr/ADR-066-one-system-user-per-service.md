# ADR-066 — One system user per service

**Status:** accepted · **Date:** 2026-12-21 · **Deciders:** owner (the parallel delivery of 2026-12-21); Claude for the names, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** —

Amends ADR-025, which runs the four services and the key commands as one user, `qpanel`, and names separate users as the answer if a
compromised service that can stop another has to end.

## Context

The four services shared the user `qpanel`. A user namespace per unit (ADR-025, note of 2026-11-29) kept one service from reading another's
environment, memory and key folder through `/proc`, but signals are checked by user: a compromised service could stop the others, and only
`--disable-sigusr1` kept it from opening Node's inspector in one. The key folder belonged to the shared user, so what kept the three
services that need no key away from it was their units' settings alone. A fifth program arrives with the domain expiry reminder.
Nothing is deployed, so no live host has to be moved.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep one user | Nothing to change | One service can stop another; the key is kept from three of them by unit settings only |
| `DynamicUser=yes` | No user to create | The key file needs a fixed owner, and the key commands must write it |
| A system user per unit | The kernel's own permission checks keep them apart; the key folder has one reader | Five users to create at the first install |

## Decision

The third option.

| Unit | User |
|---|---|
| `qpanel-public-authorization@` | `qpanel-public` |
| `qpanel-admin-authenticated-authorization@` | `qpanel-refresh` |
| `qpanel-admin-authenticated-resource@` | `qpanel-resource` |
| `qpanel-authenticated-logout@` | `qpanel-logout` |
| `qpanel-domain-reminders@` | `qpanel-reminders` |

- The key folder, the key ring, its backup settings and the folder of the encrypted ring backups belong to `qpanel-resource`, with nothing
  for a group or for others. The preflight refuses anything else, a missing user, two units that are one user, and a service that runs as the
  deploy user.
- The key commands (`ops/rotate/`) run as `qpanel-resource`, the ring's owner.
- `PrivateUsers=yes` and `--disable-sigusr1` stay. While a key command runs, the resource service shares its user.

## Consequences

- **Easier:** what one service may touch of another is decided by the user it runs as, not by a list of unit settings that has to be complete.
- **Harder:** five users at the first install; a new unit needs a user, a line in `service_user` (`ops/deploy/lib.sh`) and the preflight.
- **Revisit when:** the key commands move to a user of their own, which needs another owner for the key file that the service can still read.

## Compliance

`scripts/deploy-selftest.sh`: every unit has the user `service_user` names, no two the same; the preflight refuses the cases above.
`scripts/rotate-selftest.sh`: the key commands run as `qpanel-resource`. A violation looks like: two units with one `User=`; a key folder a
second user can read; a unit running as `qpanel-deploy`.

## Notes
