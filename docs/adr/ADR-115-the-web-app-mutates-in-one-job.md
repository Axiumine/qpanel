# ADR-115 — The web app mutates in one job

**Status:** accepted · **Date:** 2026-12-30 · **Deciders:** owner (one job, and no overload of `runner4`); Claude for the number of workers, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** [ADR-067](./ADR-067-the-web-app-mutates-in-parts-in-ci.md) · **Superseded by:** —

## Context

ADR-067 split `qpanel-admin`'s mutation run into four parts because one job exceeded its time limit on the runners of that day.
The parts ran two at a time, each with one Stryker worker per thread. Since ADR-114 both run on `runner4`, which has 80 threads:
on 2026-12-30 that made 160 workers and about 49,000 threads, and the server's metrics exporter stopped answering its scrapes.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep the parts, half the workers each | One line; a failed part is run again alone | A part left alone uses half the server; four test runs before the first mutant |
| One job over the whole of `src/` | Never more workers than one job starts; one test run before the first mutant; no list of parts to keep | A failure means running everything again |
| Hold every other job of the server while mutating (runner hooks and a host lock) | No shared cores at all | A held job sits on its runner; all CI stops for the run; GitHub does not say whether the wait counts against `timeout-minutes` |

## Decision

One job, `mutation`, over the whole of `src/`, still after `qodana` (ADR-101) and on a `v*` tag only (ADR-068), asking 100.
On CI it starts one worker per thread **minus 16** (64 on `runner4`), so that the other runners of the server keep room.
No other job is held.

## Consequences

- **Easier:** `gates.yml` has no matrix, and a new directory of `src/` needs no entry anywhere.
- **Harder:** a survivor, or a job that dies, costs the whole run again.
- **Revisit when:** the job nears its 720 minutes, or the mutants that timed out show that 64 workers still share too few cores.

## Compliance

`qpanel-admin`'s `gates.yml` has a `mutation` job with no `strategy`, and `stryker.config.mjs` sets
`availableParallelism()` minus 16 on CI.
