# ADR-033 — A database instance serves one or more environments

**Status:** accepted · **Date:** 2026-11-30 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

`db_instance.environment` held one value of the `environment` enum, or NULL for an instance "shared by every
environment". Real servers are often in between: one instance for development and testing, another for staging and
production. The old column could only call that shared, which says it also serves the two it does not. The owner asked
that the environment of a new instance be a multiple choice. A subdomain is a different thing: a name points at one
deployment.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| `environments text[]` on `db_instance`, check constraints for its values | One column, one read; `pg` hands it back as an array; the filter is one `= ANY` | The four names are written again in a constraint: a new environment needs a migration there too |
| `environments qpanel.environment[]` | The enum itself limits the values | `pg` has no parser for an array of a user-defined enum and hands it back as one string: every reader parses it, or each pool registers a parser by an OID that differs per database |
| A table `db_instance_environment` | Foreign key and primary key give "known" and "no duplicate" | "At least one" needs a deferred trigger; every read and write of an instance gains a join and a second statement |
| Keep the column, NULL meaning "several" | No migration | Cannot say which several, which is what was asked |

## Decision

The first option.

- `db_instance.environment` becomes `db_instance.environments text[] NOT NULL`, with no default. Check constraints
  require at least one value, only `development`, `testing`, `staging` and `production`, no value twice, no NULL element
  and a list of one dimension.
- There is no "shared" value any more: an instance every environment uses names all four. The migration turned every
  NULL into all four and every other value into a list of one, without moving `updated_at`. Its `down` keeps a single
  environment and turns several into NULL.
- GraphQL answers `DbInstance.environments: [Environment!]!`, in the enum's order, which is also the stored order. A
  create requires the list; an update replaces it when it names it. An empty list, a repeated name and an explicit `null`
  are `BAD_USER_INPUT`.
- The `environment` filter of `dbInstances` keeps every instance that **serves** that environment.
- The statistics keep their shape, one entry per engine for each environment and one with `environment: null`. An
  instance with exactly one environment is counted under it; one with more than one is counted in the `null` ("shared")
  entry and nowhere else, so the entries still add up to the total.
- `subdomain.environment` is unchanged: one environment, or none.

## Consequences

- **Easier:** an instance says exactly which environments use it, and a filter by environment finds all of them.
- **Harder:** "shared" in the statistics no longer means "every environment": it means "more than one", and an
  environment's own entry leaves out the instances it shares with others.
- **Harder:** a breaking change of the schema and of the API at once. `qpanel-db-setup` 0.3.0, `qpanel-common` 0.6.0, the
  resource service and the SPA go together, and the migration is applied before the new service starts.
- **Revisit when:** an environment is added or renamed (the enum and the constraint both change), or the statistics need
  to count a shared instance under each environment it serves.

## Compliance

`qpanel-db-setup`'s schema tests break each constraint once, and its migration test converts existing rows both ways.
The resource service's tests cover the input rules, the filter and the grid (a database of a shared instance appears
once). A violation looks like: a reader that expects a NULL environment on an instance, or a statistic that counts one
instance in two entries.
