# ADR-057 — Qodana runs once per release, in CI, and never on the workstation

**Status:** accepted · **Date:** 2026-12-18 · **Deciders:** owner · **Plan:** — · **Supersedes:** [ADR-055](./ADR-055-the-qodana-token-comes-from-infisical-alone-read-with-the-sdk.md), [ADR-041](./ADR-041-the-tests-and-gates-may-take-a-missing-setting-from-infisical.md) in full; amends [ADR-011](./ADR-011-blueprint-quality-gates.md) (Qodana is no longer a local gate) · **Superseded by:** where the coverage report comes from, [ADR-096](./ADR-096-the-tests-run-once-on-the-pull-request.md); that Qodana runs after mutation testing, [ADR-101](./ADR-101-on-a-release-tag-qodana-runs-before-mutation-testing.md)

## Context

Qodana ran as the last gate of `pre-commit` and `pre-push` in every package repository. It needed the `qodana` CLI, a 4.5 GB
Docker image and, since ADR-055, a stored Universal Auth secret so that the hook could read `QODANA_TOKEN` from the owner's
Infisical with `.githooks/gate-env.mjs` and `@infisical/sdk`. On 2026-12-17 the owner replaced the Infisical machine
identity; the stored secret stopped working and every push was blocked at the Qodana gate.

OIDC, which the CI jobs use and which stores no secret, cannot serve a hook: GitHub hands an identity token only to a running
workflow job, and a workstation has none. A local gate therefore always needs a secret of its own on the PC. The owner does
not want Qodana, Docker images for it or Infisical credentials on the workstation, and wants Qodana to run once, with the
release.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. Keep the local gate, give the new identity a Universal Auth secret | Findings appear at commit time | A stored secret on the PC; 4.5 GB image and ten minutes per push; one more thing to break when the identity changes |
| B. Qodana once per release, in CI, token through OIDC | No secret, no image, no Qodana on the PC; the finding stops the release | Findings appear after the push, at the tag |
| C. Qodana on every pull request and push in CI | Earliest feedback in CI | Runs for every Dependabot update; needs the OIDC token in pull-request runs (unproven for Dependabot) |

## Decision

Option B.

- The local hooks have no Qodana gate. `qodana.sh`, `.githooks/gate-env.mjs`, its types and tests, and the dev dependency
  `@infisical/sdk` are deleted from all seven package repositories. The hooks and the tests no longer read Infisical
  (ADR-041's remaining part goes with them); a test setting comes from the shell or an env file. `qpanel-common`'s
  `config/infisical` module, which a service may use at boot (ADR-040), is untouched.
- `gates.yml` of every package repository has a `qodana` job: it needs the `gates` job and runs on a tag `v*`. The gates job
  keeps its coverage report (`coverage/lcov.info`) as a workflow artifact; the `qodana` job downloads it, installs the
  Qodana CLI pinned by version and SHA-256, and scans with `qodana.yaml` (thresholds and licence audit unchanged).
- `QODANA_TOKEN` is read in that job alone, by `.github/tools/read-infisical-secret.py` (the same file in every package
  repository, checked by `scripts/hooks-drift-check.sh`): the job's GitHub OIDC token, logged in to Infisical as the project's
  machine identity, then the secret from `/shared` or `/<repository>` on `dev`. The Infisical settings are on that step only.
  The job is separate from `gates` because it holds the `id-token` and runs no package code (`yarn install` runs no script).
- Trust: the identity's OIDC subject is `repo:Axiumine@286713559/qpanel*:ref:refs/tags/v*` (the owner sets it in Infisical);
  its audience is the Infisical address; its role reads `dev` and nothing else.
- `qpanel-common` and `qpanel-db-setup` already release on a tag: `release.yml` calls `gates.yml` and now grants it
  `id-token: write`, which only the `qodana` job uses; a failed Qodana job fails the call and so stops `build` and `publish`.
  The five unpublished repositories have no release workflow: their `gates.yml` now also runs on a tag `v*`.

## Consequences

- **Easier:** nothing of Qodana on the workstation; a changed Infisical identity cannot block a push; pushes are faster.
- **Harder:** a Qodana finding shows up at the tag, not at the commit; the release needs the Infisical server reachable from
  the runner (an `--allow-lan-endpoint` of the installer).
- **Revisit when:** the owner wants Qodana per pull request (option C), or Dependabot runs are shown to receive OIDC tokens.

## Compliance

`grep -ri 'qodana.sh\|gate-env' .githooks package.json` finds nothing in a package repository. `scripts/hooks-drift-check.sh`
fails when a repository's `read-infisical-secret.py` differs from `qpanel-common`'s or is missing. A `qodana` job that gets
an `INFISICAL_*` setting outside its last step, or a package script run in that job, is a violation.

## Notes

- 2026-12-18: the first release run decides whether `QODANA_TOKEN` is in `/qpanel-<repo>` of the `dev` environment for every
  repository; a missing one fails the job with the folder named.
- 2026-12-18: first real run, tag `v0.1.1` of `qpanel-authenticated-logout` (the tag `v0.1.0` skipped the job, see below): the scan
  ran on the hardened runner, read the token through OIDC, loaded the coverage report (100% of lines) and uploaded its report to
  Qodana Cloud; the job passed (one new moderate finding, a vulnerable declared dependency). Tags cannot be deleted (a repository
  ruleset), so both tags stay. Two things the first run taught: `success()` is false when a job earlier in the chain was skipped
  (`approval` is skipped on a tag), so the job reads `needs.gates.result`; and the runner's Docker is rootless, so the scan runs with
  `--user 0:0` (root in the container is the runner's own user) and its cache and config live under the job's temp folder.
- 2026-12-21: ADR-061 removed the runner's network guard: the Infisical server needs no option of the installer.
