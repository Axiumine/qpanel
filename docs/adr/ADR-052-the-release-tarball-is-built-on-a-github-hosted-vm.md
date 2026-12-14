# ADR-052 — The release tarball is built on a GitHub-hosted VM

**Status:** accepted · **Date:** 2026-12-14 · **Deciders:** Claude, under the owner's standing instruction to decide defaults; the owner corrects · **Plan:** Phase 19 · **Supersedes:** — · **Superseded by:** —

Amends ADR-027, which says that `publish` is the only GitHub-hosted job and that a second one "needs a new decision". This is that decision.

## Context

ADR-027 builds the npm tarball in a `pack` job on a self-hosted runner, and a hosted `publish` job checks its SHA-256 and publishes it. Two things are wrong with that (S-04):

- The runner is shared and persistent. Everything a job leaves behind (a cache, a poisoned `node_modules`, a patched Node) is there for the next job, and the next job is the one that builds a package that holds the secret cipher (`qpanel-common`) and the database setup (`qpanel-db-setup`).
- The digest check proves nothing: the same job that built the file computed the digest the publish job compares it with. Whoever controls `pack` controls both. npm's provenance statement is then true of a poisoned build too.

ADR-014 chose self-hosted runners because installing the packages needed an npm token. That token is gone (ADR-045, ADR-048): both packages are public and nothing in the build needs a secret.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep `pack` on the self-hosted runner | Nothing to change | The two points above stay |
| Build in the hosted `publish` job | One hosted job | The job that holds `id-token: write` would run `yarn install` and the package's `prepack`: a dependency script could ask for the OIDC token and publish anything |
| A hosted `build` job with no permissions, then a hosted `publish` job | Fresh VM per build, nothing persists; the job that can publish runs no package code; the digest is computed by a job that nothing before it could have touched | A second GitHub-hosted job; a few more GitHub-hosted minutes |
| Rebuild in a hosted job and compare with the self-hosted tarball | Detects tampering | Two builds, and the self-hosted one still exists and is still shared |

## Decision

The third option. In `qpanel-common` and `qpanel-db-setup`, `release.yml` runs:

1. **gates**, self-hosted, as before;
2. **build**, `ubuntu-24.04`, `permissions: contents: read` and nothing else: checks the tag against `package.json` and `main`, installs the dependencies with no lifecycle script (`YARN_ENABLE_SCRIPTS=false`, `--mode=skip-build`), runs `npm pack`, uploads the tarball and prints its SHA-256 in the job summary;
3. **publish**, `ubuntu-24.04`, `id-token: write`, environment `npm-publish`: checks out nothing, installs nothing, verifies the digest, publishes with `--ignore-scripts`.

The environment `npm-publish` is limited to `v*` tags and has no reviewer: a tag push publishes by itself (owner, 2026-12-14, S-11). The trusted publisher on npmjs.org names the workflow file and that environment. A tag ruleset lets only repository admins create `v*` tags.

Anyone can check a release: `git checkout v<version> && yarn install --immutable && npm pack`, and the SHA-256 of the file must equal the one in the job summary of the `build` job.

## Consequences

- **Easier:** nothing a self-hosted job leaves behind reaches a published file; a release is checkable by a rebuild on any machine.
- **Harder:** two GitHub-hosted jobs, not one. A build that is not reproducible (a timestamp in `dist/`) shows as a different digest; the first release after this change is the test.
- **Revisit when:** npm accepts self-hosted runners for trusted publishing (then `publish` can come back to a hardened runner), or the build needs a secret again.

## Compliance

`grep -n 'runs-on' .github/workflows/release.yml` shows `[self-hosted, Linux, X64]` for `gates` (through `gates.yml`) and `ubuntu-24.04` for `build` and `publish`, and no other job. `build` declares no `id-token`; `publish` declares no checkout and no install.

## Notes

- 2026-12-14: written with Phase 19 of the fix plan. The owner's settings (the environment's branch and tag policy, the tag ruleset, the npm trusted publisher naming the environment, "trusted publishing only") are applied with the owner's approval; the workflow works before and after them.
