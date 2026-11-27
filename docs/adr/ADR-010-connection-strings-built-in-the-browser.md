# ADR-010 — Connection strings and create scripts built in the browser

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D10 · **Supersedes:** — · **Superseded by:** —

## Context

For every application database user and management account, the SPA shows connection URIs, CLI commands,
driver snippets, env vars and create scripts for MongoDB, PostgreSQL, MySQL and Redis. Each needs the
password.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Server returns every format, password included | Simple client | Plaintext in a dozen fields of one response, more surface for caches and logs |
| Server reveals the password once; the browser builds the formats | One audited reveal; plaintext appears in one field; builders are pure functions, fully testable | The builders ship to the browser |

## Decision

Pure functions in `qpanel-common` build every format from the instance, node, user and password. The SPA
imports them, calls `revealSecret(id)` once (audited, ADR-007), and builds the outputs in component state.
Before reveal, every output is shown with the password masked. User names and passwords are
percent-encoded in URIs and quoted for shell and SQL.

## Consequences

- **Easier:** one reveal per view; the builders are unit-tested with 100% coverage and mutation score.
- **Harder:** `qpanel-common` must build for the browser too, so its builders import no Node module.
- **Revisit when:** a non-browser client needs the same outputs; it can import the same functions.

## Compliance

No GraphQL type has a field holding a connection string with a password; the builders' module imports no
`node:` module.
