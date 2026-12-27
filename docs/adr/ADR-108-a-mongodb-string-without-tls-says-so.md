# ADR-108 — A MongoDB connection string without TLS says so

**Status:** accepted · **Date:** 2026-12-27 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

The connection strings of a MongoDB instance said `tls=true` when "Uses TLS" was on, and nothing when it was off. A
`mongodb+srv://` string turns TLS on when it says nothing, so such a string did not match the instance. The owner asked for
`tls=false` in every MongoDB connection string of an instance without TLS.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Always write `tls=true` or `tls=false` | the string says what the instance says, whatever the scheme | one more option to read |
| Write `tls=false` for `mongodb+srv://` alone | the shortest strings | not what the owner asked for |

## Decision

The first, in `qpanel-common` 0.35.1: every URI, the snippets and environment variables built on it, and the URI `mongosh`
takes for a lone IPv6 node. `mongosh`'s `--tls` flag and the split variable `MONGODB_TLS` are not connection strings and are
unchanged.

## Consequences

- **Easier:** a pasted string behaves as the instance is described.
- **Harder:** nothing found.
- **Revisit when:** TLS of an instance gets a third value.

## Compliance

`test/connectionMongodb.test.mts` of `qpanel-common` holds the strings.
