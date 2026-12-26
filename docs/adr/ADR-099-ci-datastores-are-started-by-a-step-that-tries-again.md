# ADR-099 — The CI datastores are started by a step that tries again

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** agent (the owner asked for the fix) · **Plan:** — · **Supersedes:** [014](./ADR-014-ci-on-self-hosted-runners-only.md), in part (PostgreSQL is no longer a `services:` container) · **Superseded by:** —

## Context

The gates of four repositories started PostgreSQL as a `services:` container published with `127.0.0.1::5432`. On the
runners' rootless Docker, `dockerd` picks that random host port from its own table, inside RootlessKit's network namespace,
where the ports the host holds are not seen. When the host already had the port, the bind failed ("RootlessKit
PortManager.AddPort(): … bind: address already in use"), "Initialize containers" failed, and the job was run again by hand
(2026-12-22 and 2026-12-23, qpanel-db-setup and qpanel-public-authorization). No step can act before or after that failure.

The Redis cluster was already a `docker run` step, with its three ports derived from the run id: the same failure was
possible when another job of the host, or a container a killed job left, held one of them.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| `docker run` in a step, tried again when the port does not bind | works on every runner, whatever its setup; no restart is needed for `max_connections` | the job starts and removes the container itself |
| Give every rootless daemon its own port range, reserved on the host | the workflows stay as they are | each runner host has to be set up so, and nothing in these repositories can check it; a new host brings the failure back |
| A fixed host port per job | simple | `services:` cannot compute one, and two jobs of a host collide |
| Run the job again | nothing to write | the failure stays |

## Decision

The first option.

- PostgreSQL is started by `docker run -p 127.0.0.1::5432`, up to 10 times, and waited for over TCP. `max_connections` is
  given at the start, so the container is never restarted, which would publish the port again.
- The Redis cluster tries the next block of ten ports, up to 10 blocks of 12000-12999.
- Every datastore container and its volumes are removed by a step that always runs.

## Consequences

- **Easier:** a busy port costs seconds and a warning in the log, not a failed job. A run that needs no datastore (a push
  to `main`, documentation only) starts no PostgreSQL.
- **Harder:** the start, the wait and the removal are written in each of the four `gates.yml`; keep them in step by hand.
- **Revisit when:** the runners stop using rootless Docker, or Actions can retry a `services:` container.

## Compliance

No `gates.yml` of the workspace declares `services:`, and none publishes a port without trying again.
