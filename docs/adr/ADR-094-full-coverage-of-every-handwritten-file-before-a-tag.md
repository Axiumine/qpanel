# ADR-094 — Full coverage of every handwritten file before a tag

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** which run the coverage of a tag is read from, [ADR-096](./ADR-096-the-tests-run-once-on-the-pull-request.md)

## Context

The coverage gate asks 100% on all four metrics, and `coverage-exempt.txt` lists what it does not count. That list held startup
files (`index.mts`, `main.mts`, `instrument.mts`, `bin.mts`, `main.tsx`) and the mutation-check script: handwritten code that no
test ran. A release could be tagged with it.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Count every handwritten file | 100% means all the code somebody wrote | the entry files need tests with their imports mocked |
| Exclude nothing at all | one rule with no list | tests of generated code that nobody can fix by hand |
| Keep the lists | no work | 100% with code outside it |

## Decision

Count every handwritten file. No tag is pushed in any repository until the commit to be tagged has 100% coverage, read from the
CI run of that commit (`yarn test:cov`), with no baseline and no handwritten file excluded. Only generated code, type declaration
files and style sheets stay in `coverage-exempt.txt`.

## Consequences

- **Easier:** a green tag says the startup code ran in a test too.
- **Harder:** a new entry file needs its test in the change that adds it.
- **Revisit when:** a file appears that no test can load at all.

## Compliance

`scripts/coverage-audit.mjs` fails when the list and the report disagree. A handwritten file added to `coverage-exempt.txt` or to
the coverage `exclude` is a violation. Before a tag, the run of the commit shows the coverage step as passed, not skipped.

## Notes
