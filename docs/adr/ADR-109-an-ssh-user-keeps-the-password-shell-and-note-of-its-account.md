# ADR-109 — An SSH user keeps the password, shell and note of its account

**Status:** accepted · **Date:** 2026-12-27 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** ADR-043, in part (no secret or note on the user) · **Superseded by:** ADR-110

## Context

The owner asked to add users to a server with an optional password, an optional terminal shell (`/bin/bash`, `/bin/sh`)
and a note. ADR-043 keeps a password and a note on each way to log in, and none on the user. It named the condition that
reopens it: a secret that belongs to the user whatever the way. The password of the account is one: the console, `su` and
`sudo` ask it, also of a user who logs in over SSH with a key alone.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Columns on `ssh_user` for the shell, the note and the account's password | One place, whatever the ways; nothing moves | Two kinds of password on a user |
| The password typed on the user makes a way `password` | No new secret column | It says SSH takes the password, which it may not |
| A table of server accounts beside the SSH users | SSH users stay as they are | The same account listed twice on a server |

## Decision

The first option: `ssh_user` gains `shell`, `notes` and `id_password_secret`, each optional. The password is a `secret` row
of purpose `ssh_user.password`, deleted with its user by a trigger, and only `revealSecret` answers it. The ways to log in
and their secrets stay as ADR-043 has them: a user still has one way at least.

## Consequences

- **Easier:** an account's password and shell are recorded once, also for a user who logs in with a key.
- **Harder:** a password that SSH and `sudo` both ask is typed on the user and on the way.
- **Revisit when:** a server account is wanted that cannot log in over SSH.

## Compliance

The migration holds the unique and foreign keys and the trigger, and refuses to go back while a password is kept. Its
tests, and those of the resource service and the web app, cover that the password is stored, replaced, removed and never
answered. A violation looks like a plaintext in an answer, or a secret that outlives its user.

## Notes

- 2026-12-27: the comment of migration `20261227040000-ssh-user-account` names this record ADR-107, the number it had
  while the migration was written. ADR-107 went to another change that landed first; a released migration is not edited.
