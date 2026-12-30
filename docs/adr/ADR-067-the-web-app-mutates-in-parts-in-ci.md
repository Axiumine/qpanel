# ADR-067 — The web app mutates its source in parts in CI

**Status:** accepted · **Date:** 2026-12-22 · **Deciders:** Claude, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** [ADR-115](./ADR-115-the-web-app-mutates-in-one-job.md)

## Context

`qpanel-admin`'s mutation gate ran as one job over all of `src/`. It was cut at 120, 240 and 350 minutes with no survivor, and the number
of mutants grows with the app. An exceeded `timeout-minutes` reads as `cancelled`, so the required check could not be passed.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A higher timeout | Nothing to build | One job holds a runner for most of a day, and the limit comes back as the app grows |
| Mutate only what a change touches | Short | A test weakened elsewhere lets a mutant live; the score stops meaning all of `src/` |
| Split `src/` into fixed parts, one job each | The same score over the same files, in parallel | A part list to keep complete; four runners at once |

## Decision

The third option. `scripts/mutation-shards.mjs` names four parts (`pages`, `records`, `machines`, `core`), each with a break threshold of
100. In `gates.yml` the job `checks` runs every gate but mutation, `mutation` is a matrix over the parts, and `gates`, which only reads their
results, stays the required check. A test and the workflow's planning step fail when a file Stryker mutates is in no part or in two.
The parts run on a `v*` tag only, and no hook mutates
(ADR-068).

## Consequences

- **Easier:** the gate fits its time limit and reports each part on its own.
- **Harder:** `qpanel-admin`'s `gates.yml` is no longer the copy the other repos carry, and a new directory of `src/` has to be added to a
  part.
- **Revisit when:** a part nears the limit again, or another repo needs the split.

## Compliance

`test/scripts/mutationShards.test.ts` covers the parts. A violation looks like a lower threshold in one part, a source file in none, or a
`gates` job that passes while a part did not.
