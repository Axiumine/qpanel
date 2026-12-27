# ADR-098 — No tag without a green full-app test

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** ADR-104 in part

## Context

The full-app test (ADR-097) runs on the parent pull request that moves the sub-repo pointers, the edge or the test itself. A
tag cannot be moved, and a product release is the parent's tag: it pins the versions a deploy installs.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Green full-app test before any tag | a failure is found while nothing is published under a version | a release waits for the test |
| Run it on the tag | the test sits next to the release | the version is already spent when it fails |

## Decision

No version tag of the product is pushed, in the parent or in a service or the web app, unless the full-app test passed on the
parent pull request whose tree pins exactly the commits to be tagged. `qpanel-common` and `qpanel-db-setup` are tagged first,
because the services install them from npm.

The order of a release: tag the two packages that changed; merge the parent pull request that pins the versions, with the
full-app test green; tag the changed services and the web app; tag the parent.

## Consequences

- **Easier:** what is tagged has been installed from nothing and used, feature by feature.
- **Harder:** a release needs a parent pull request before the service tags.
- **Revisit when:** the parent gains a release workflow that can check this itself.

## Compliance

The `e2e` run of the pull request is green, not skipped. It is not a required check of the ruleset, because it runs only when a
watched path changes: whoever tags looks at it. No workflow enforces this rule yet.

## Notes
