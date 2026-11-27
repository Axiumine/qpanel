# ADR-001 — A root repo and seven sub-repos, tracked as submodules

**Status:** accepted · **Date:** 2026-11-25 · **Deciders:** owner · **Plan:** D1 · **Supersedes:** — · **Superseded by:** —

## Context

qPanel is built from the blueprint (`/media/nvme/websites/fullstack-marketplace-blueprint`), which is a
polyrepo: one repo per service, library and frontend, pinned by a parent repo as submodules. qPanel has six
deployables (four services, one SPA, the nginx config) and two packages (`qpanel-common`, `qpanel-db-setup`).
The GitHub org `Axiumine` is on the free plan, so private repos get no branch protection or required checks.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Monorepo (workspaces) | One commit per change; no pointer bumps | Departs from the blueprint, whose hooks, CI and scripts assume one package per repo; one gate run covers everything |
| Polyrepo, no parent | Each repo stands alone | No single place that says which versions work together |
| Polyrepo + parent with submodules | Same layout as the blueprint, so its hooks, CI and habits port as they are; the parent pins a tested combination | A change touching N repos is N+1 commits; `git submodule update` leaves a detached HEAD |

## Decision

Root repo `Axiumine/qpanel` plus seven sub-repos as submodules, all private: `BEs/qpanel-common`,
`BEs/qpanel-db-setup`, the four services under `BEs/`, and `qpanel-admin`. `.gitmodules` uses relative URLs
(`../<repo>.git`) with `branch = main`. The nginx config is a folder of the root repo (`nginx/`), not a
repo: it has no package and no gates of its own beyond the secret guard.

## Consequences

- **Easier:** the blueprint's hooks, `gates.yml` and scripts port with little change; each repo keeps its own
  coverage and mutation gates.
- **Harder:** one logical change is one commit per touched sub-repo plus one in the parent that bumps the
  pointers. After `git submodule update`, run `git submodule foreach 'git switch main'` before editing.
- **Revisit when:** the repo count grows past what pointer bumps can keep straight, or the org gains
  branch protection and a monorepo's single gate becomes cheaper than eight.

## Compliance

`git submodule status` in the root lists exactly the seven repos. A sub-repo commit that the parent never
pins is not released.
