# ADR-029 — A linked worktree without an env file reads the main working tree's

**Status:** accepted · **Date:** 2026-11-28 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

Several sessions share the code folders, so every change is made in a linked git worktree beside its repository
(`<repo>-worktrees/<branch>`). A worktree holds no ignored file. The gates need one: Qodana reads `QODANA_TOKEN`
from the repo's `.env`, the datastore checks and the test setups read keys from it. So every new worktree needed a
copy made by hand, by the owner, because the assistant's secret-file guard refuses to copy such a file. Each copy was
one more file holding secrets, and went stale when the original changed.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| The owner copies the file into each worktree | No change to the gates | Manual for every worktree; secrets multiply and go stale |
| A symlink in each worktree | One set of values | Still created per worktree, by hand; the same guard refuses it |
| The hooks export the main tree's values into the environment | Tests unchanged | Values read into shell variables and handed to every child process; a precedence that differs from the loaders' |
| Every reader asks which file to read, and gets a path | Nothing created, copied or moved; a worktree's own file still wins | Every reader has to follow the one rule |

## Decision

The last one (owner, 2026-11-28: "hooks fall back to the main working tree's env file when a worktree has none;
nothing is copied or printed").

- **The rule** is `.githooks/env-file.sh`, byte-identical in all eight repositories. A working tree's own file, of
  any kind (empty or a broken link included), is the one read. Without one, a **linked** worktree reads the file of
  the same name in its repository's **main** working tree, if there is one. Everywhere else nothing changes.
- **The main working tree** is found from `git rev-parse --git-common-dir` and, for a submodule, the
  `core.worktree` of that directory. `git worktree list` is not asked: for a submodule it names the directory under
  `.git/modules/`. The checkout found must share that git directory, so a stale `core.worktree` borrows nothing.
- **Who follows it:** `pre-commit`'s check of the env lines (`.env`, `.env.shared`), the datastore-key and
  `QODANA_TOKEN` checks of `pre-commit` and `pre-push`, `qodana.sh`, and the TypeScript test setups
  (`test/support/borrowedEnv.mts`). The SPA's tests read no env file.
- Only paths pass between them. No value is printed, copied, written or put on a command line.

## Consequences

- **Easier:** a new worktree commits and pushes with no step by the owner, and there is one file per repository to
  keep current.
- **Harder:** a change to the main tree's file reaches every worktree's gate at once; a broken line in it blocks
  commits in all of them, as it does in the main tree.
- **Not covered:** a service, the db-setup CLI or Vite started by hand in a worktree reads only the files at and
  above the checkout. A submodule checked out inside a worktree of the root is a repository of its own, not a linked
  worktree, and borrows nothing. The workspace's `.env.shared` is still found by walking up, which reaches it from a
  worktree beside its sub-repo.
- **Revisit when:** worktrees are made outside the workspace folder, or a gate needs a file this rule does not name.

## Compliance

`scripts/env-fallback-selftest.sh`, run by the root's `pre-push`, proves the rule on a plain repository, a submodule
and their linked worktrees, with made-up files, through the real `pre-commit`, and that no value is printed.
`scripts/hooks-drift-check.sh` fails on a copy of the rule that differs from the root's. A reader that names `.env`
directly, in a hook or in `qodana.sh`, is a violation.

## Notes
