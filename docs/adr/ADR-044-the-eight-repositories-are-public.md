# ADR-044 — The eight repositories are public

**Status:** accepted · **Date:** 2026-12-02 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

qPanel was built in eight private repositories of the `Axiumine` org: the root and seven submodules. The owner wants it to be a public
project, as the blueprint it copies (`fullstack-marketplace-blueprint`) and `koa-utils` already are. Three things had to be checked first:

- **Secrets.** A gitleaks scan of every repository's full history found no real secret: its hits are vendored semgrep rule text, test
  fixtures named `TOKEN` or `ACCESS`, and a documentation placeholder.
- **The owner's network.** The files held the LAN domain, the database subnet and the three Redis node addresses. They name no secret, but
  they describe the layout of a private network.
- **The runners.** Every `gates.yml` and `codeql.yml` runs on `pull_request` on the owner's self-hosted runners, and the org's default
  runner group allows public repositories. A public repo lets a stranger open a fork pull request whose workflow would run there.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A. Go public as is | No work | The LAN layout is published in every file |
| B. Replace the LAN values with placeholders, then go public | Files describe no private network; gates and tests unchanged | The old values stay in git history |
| C. B, then rewrite every history | Nothing left in history | Breaks every clone, pin and tag; the author address is already public through the blueprint |
| D. Root only | Smallest exposure | The submodule links point at private repos, so nobody can clone the services |

## Decision

**B.** The LAN names become `example.internal` names and the addresses documentation addresses (RFC 5737, `192.0.2.0/24`). Test sample
addresses that are not a node's stay as they are. All eight repositories are public, and each one's fork pull request policy is
`all_external_contributors` (the same as `koa-utils`), so no workflow of a fork runs on a self-hosted runner until the owner approves it.

## Consequences

- **Easier:** anyone can clone the project with `git clone --recurse-submodules` over HTTPS, no account needed (root README, "Clone").
- **Harder:** the real LAN values are in old commits for good. A new value of that kind must never be committed: use a placeholder in a
  file and the real value in the shared env file, a repo's own env file, or Infisical. CodeQL and Scorecard, which skip private repos, now run.
- **Revisit when:** a stranger needs to run CI without approval (then move the runners off the LAN), or the old history must be erased.

## Compliance

`git grep -nE 'gio\.lan|192\.168\.100\.20[123]'` in each repository returns nothing. The setting is checked with
`gh api repos/Axiumine/<repo>/actions/permissions/fork-pr-contributor-approval`, which must answer `all_external_contributors`.
A new repository of the project gets the same setting the moment it becomes public. The npm package stays private (ADR-027).

## Notes

- 2026-12-02: made public, in the order common, db-setup, the four services, the SPA, the root.
- 2026-12-03: `qpanel-common`'s npm package is public too, as `@axiumine/qpanel-common` (ADR-045). `qpanel-db-setup`'s stays private.
