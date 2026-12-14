# ADR-027 — Releases are published from a tag with npm trusted publishing

**Status:** accepted · **Date:** 2026-11-28 · **Deciders:** owner · **Plan:** D13, D14 · **Supersedes:** ADR-021; the staged approval of ADR-013; ADR-014 for one job · **Superseded by:** —

## Context

`@thedoctorweb_agency/qpanel-common` and `qpanel-db-setup` are private npm packages (ADR-013, ADR-022). The owner does
not want to type a one-time code for every release. ADR-021 answered with a release bot whose 2FA seed would live on
this PC, and it cannot be set up: npm stopped new authenticator-app (TOTP) enrollments in October 2025, so a new
account gets only a passkey or a security key, which a script cannot use.

npm also removes direct publishing with a token that skips 2FA in January 2027. Its trusted publishing (OIDC) needs
neither token nor code, and accepts GitHub Actions on GitHub-hosted runners only; self-hosted runners are announced as
future work. ADR-014 forbids GitHub-hosted runners.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Trusted publishing, with one publish job on a GitHub-hosted runner | No token, no code, nothing secret to keep or rotate; the supported path | One exception to ADR-014; uses a few GitHub-hosted minutes |
| A granular token that bypasses 2FA, publishing directly | Works today with no change to CI | npm removes it in January 2027; a leaked token publishes by itself |
| Keep approving each staged release with a code | Safest; nothing changes | Every release waits for the owner |

## Decision

The first. In `qpanel-common` and `qpanel-db-setup`, pushing a tag `v<version>` runs `.github/workflows/release.yml`:

1. **gates**: the repo's own `gates.yml`, called as a workflow, on the self-hosted runners;
2. **pack**, self-hosted: refuses a tag that is not `v<version of package.json>` or a commit that is not on `main`,
   builds the tarball, records its SHA-256 and uploads it as a short-lived artifact;
3. **publish**, on `ubuntu-24.04`: the only job of qPanel on a GitHub-hosted runner. It checks out nothing, installs
   nothing and holds no secret. It verifies the SHA-256 and runs `npm publish` on the tarball with `--ignore-scripts`,
   authenticated by the workflow's identity (`id-token: write`).

The owner configures the trusted publisher once per package on npmjs (repository, workflow `release.yml`, `npm publish`
allowed). `~/.local/bin/qpanel-release`, the staged approval and the owner's publish token are no longer used.

## Consequences

- A release waits for nobody, and runs only from a commit that passes every gate.
- Whoever can push a tag to one of the two repos can publish that package, and only that package. This is the trust
  ADR-021 gave to the account on this PC, now held by write access to the repository.
- The publish job sends the built tarball through GitHub's artifact storage; the packages are private and hold no secret.
- Private repositories get no provenance statement.
- npm drops a new trusted publisher configuration that has not published within two days: configure it just before a
  release.
- Once the first release has gone through, the owner can set each package to refuse token publishing.

## Compliance

Every other job still declares `runs-on: [self-hosted, Linux, X64]`. The exception is the job named `publish` in
`release.yml`; a second GitHub-hosted job needs a new decision.

## Notes

If npm starts accepting self-hosted runners, move the `publish` job back and supersede this.
- 2026-12-14: ADR-052 moves the build of the tarball from the self-hosted `pack` job to a hosted `build` job (S-04); `publish` is unchanged but for its environment.
