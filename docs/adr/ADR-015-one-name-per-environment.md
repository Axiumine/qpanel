# ADR-015 — Every database, role and Redis user carries its environment

**Status:** accepted · **Date:** 2026-11-26 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** [ADR-074](./ADR-074-no-staging-server.md) in part (the `staging` environment)

## Context

qPanel runs in four environments: `dev` and `test` on the developer's PC, `staging`, `prod`. The PostgreSQL
and Redis servers are shared (ADR-005), so one environment's credentials, keys or schema could reach
another's data through a copied env file. The first bootstrap used names without the environment
(`qpanel`, `qpanel_app`, Redis user `qpanel`), and the owner asked for explicit names to avoid mistakes.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| One set of names, separated by server | Short names | Every environment shares these servers, so nothing would separate them |
| Names that carry the environment | A wrong env file fails to log in instead of writing to the wrong data | Longer names |

## Decision

- PostgreSQL: one database `qpanel_<env>` per environment, each with a `qpanel` schema and two roles:
  `qpanel_<env>_migrator` owns every object and is used only by `qpanel-db-setup`;
  `qpanel_<env>_app` has data access only, no DDL, and is what the services use. One script creates them:
  `sql/bootstrap.sql -v env=<env>`.
- Redis: one ACL user per environment (`qpanel_dev` on the PC for the app and the tests, `qpanel_staging`,
  `qpanel_prod`), limited to keys and channels `<user>:*`. `REDIS_KEY` = user plus a colon; integration
  tests add `test:` (`qpanel_dev:test:`).
- No two environments share a role, a password or a key. Each machine has its own `.env.shared`.

## Consequences

- **Easier:** an env file copied to the wrong machine fails at login; the audit log stays append-only because
  the app role owns nothing.
- **Harder:** four bootstraps; staging and production each need their own run and their own passwords.
- **Revisit when:** never expected.

## Compliance

`pg_roles` and `ACL USERS` list no `qpanel*` name without an environment suffix; no service env file holds a
migrator URL.

## Notes

- 2026-11-27: the objects with the old names were dropped (PostgreSQL had none left; Redis user `qpanel` on
  the three masters). `dev` and `test` were bootstrapped on the Patroni leader, and `qpanel_dev` was created
  on every Redis master.
