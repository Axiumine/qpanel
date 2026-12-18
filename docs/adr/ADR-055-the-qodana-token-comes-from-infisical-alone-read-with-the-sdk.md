# ADR-055 — The Qodana token comes from Infisical alone, read with the official SDK

**Status:** accepted · **Date:** 2026-12-16 · **Deciders:** owner · **Plan:** — · **Supersedes:** [ADR-041](./ADR-041-the-tests-and-gates-may-take-a-missing-setting-from-infisical.md) in part (the token, and the client the gates read with) · **Superseded by:** [ADR-057](./ADR-057-qodana-runs-once-per-release-in-ci-and-never-on-the-workstation.md)

## Context

ADR-041 let a gate take `QODANA_TOKEN` from an env file, the shell or Infisical, in that order, and read Infisical with the
hand-written client of `qpanel-common` (ADR-040 had turned the official SDK down for the packages it brings into a service).
The owner decided on 2026-12-16 that every project reads `QODANA_TOKEN` from the Infisical server on the LAN, with the SDK.
With three places for one token, a stale copy could shadow the right one and nobody could tell which had been used.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep ADR-041 and only remove the env-file line | Smallest change | Not what was decided: no SDK, and a shell value would still win |
| `@infisical/sdk` for the services too | One client everywhere | ADR-040's reason stands: AWS signing packages, `zod` and `typescript` in a running service |
| `@infisical/sdk` in the gates only, the token from Infisical alone | One place for the token; no service changes | A dev dependency of about 60 MB in every package repository |

## Decision

- `.githooks/gate-env.mjs`, the same file in every package repository, reads Infisical with `@infisical/sdk`, a dev
  dependency. The services still read it at boot with `qpanel-common`'s own client (ADR-040 is unchanged for them).
- `QODANA_TOKEN` comes from Infisical and nowhere else: `gate-env` drops a value the shell or an env file holds,
  `qodana.sh` reads no env file, and the hooks only check that the `INFISICAL_*` settings are there. It is in the folder
  named after the repository.
- Every other setting keeps ADR-041's order: what is set wins, Infisical is asked only for what is missing.
- The guarantees of the hand-written client stay in `gate-env`: an https address only, redirects refused, a later folder
  wins, and no message quotes a value, an address or the SDK's own text.

## Consequences

- A commit or push that runs Qodana now needs the Infisical server: with it down, or the token missing or malformed, the
  gate fails closed. CI runs no Qodana and no `INFISICAL_*` setting, so it is not affected.
- A `QODANA_TOKEN` line left in an env file does nothing and can be removed.
