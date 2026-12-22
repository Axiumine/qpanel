# ADR-074 — No staging server: the first deployment goes to production

**Status:** accepted · **Date:** 2026-12-22 · **Deciders:** owner; Claude for the rehearsal, under the standing instruction to decide defaults · **Plan:** Phase 23 · **Supersedes:** the `staging` host of [ADR-025](./ADR-025-one-host-deploys-with-systemd.md) and the `staging` environment of [ADR-015](./ADR-015-one-name-per-environment.md) · **Superseded by:** —

## Context

ADR-015 and ADR-025 planned a `staging` host, on which a release and each key rotation would be tried before `prod`. No server
runs qPanel yet, and one person uses it. The owner decided on 2026-12-22 that the first deployment goes to production.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. A staging host first, then production | Deploy, rollback and rotations are tried where nothing can be lost | A second host, database, Redis user and set of keys to make and keep, for one user |
| B. Production only, its first install tried while it holds no real data | One host to make and keep | After the first install, a release meets a real host in production only |

## Decision

Option B.

- qPanel itself runs in three environments: `dev`, `test` and `prod`.
- The first install on the production host is the rehearsal. The deploy, a rollback, both key rotations, a backup and a restore
  drill each run once there with made-up data. Real credentials go in only after that.
- The scripts of `ops/` still accept `staging` as a name: removing it would change tested code for no gain.
- The environment `staging` of a client's service or database is data that qPanel stores. It stays.

## Consequences

- **Easier:** one database, one Redis user, one set of keys and one host.
- **Harder:** a later release or rotation is not tried on another host first. What stands in the way of a bad one is CI, the
  preflight, the backup before it, and the deploy script's own rollback. No script reverts a migration, so a release that has
  one needs a fresh backup first.
- **Revisit when:** a release breaks production in a way that a second host would have shown.

## Compliance

`docs/roadmap.md`, `docs/environments.md` and `docs/architecture.md` name no staging host.
