# ADR-102 — A MongoDB application database user has an authentication database

**Status:** accepted · **Date:** 2026-12-27 · **Deciders:** owner; Claude for the shape, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

A management account (`db_account`) stores MongoDB's authentication database (`authSource`). An application database user did
not: its connection outputs took the instance's `authSource` parameter, then the application database. A user made in another
database, often `admin`, got wrong outputs. The owner reported it on 2026-12-27.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. A column on `app_database_user` | As `db_account`; in MongoDB the authentication database belongs to the user | Typed once for each user |
| B. A column on `app_database` | Typed once for each database | Two users of one database can authenticate against different ones |

## Decision

- Option A. `app_database_user.auth_database`, nullable, MongoDB only: the service refuses it for another engine, up to 64
  characters, as for an account.
- Left empty, the outputs do as before: the instance's `authSource`, then the application database.
- The create script makes the user in its authentication database and keeps its roles on the application database.

## Consequences

- **Easier:** the connection outputs of a user are right wherever the user was made.
- **Harder:** nothing.
- **Not changed:** users already stored have none.
- **Revisit when:** a database wants one value for all its users.

## Compliance

The tests of `qpanel-db-setup`, `qpanel-common`, the resource service and the web app, and the database test of `e2e`.
