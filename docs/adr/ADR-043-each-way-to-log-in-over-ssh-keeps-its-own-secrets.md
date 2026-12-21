# ADR-043 — Each way to log in over SSH keeps its own password, one-time secret and note

**Status:** accepted · **Date:** 2026-12-01 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** Phase 14 · **Supersedes:** ADR-039, in part (a user's password, one-time secret and notes) · **Superseded by:** —

## Context

ADR-039 gave an SSH user any number of ways to log in, and one password, one one-time code secret and one note for all
of them. The ways of one user are not the same login: one asks a password and a code, another a key and a different
password. The owner asked for the three fields on each way.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Keep the user's fields and add optional ones on a way that override them | No data moves | Two places for each secret, and a rule to say which wins |
| Two arrays on `ssh_user`, parallel to `logins` | No new table | No foreign key from an array element, so a secret could be lost or shared; a way has no identity |
| A table of ways, one row each | A way has an id, constraints and a trigger; secrets stay rows of the vault | A migration that moves data, and a change to the API |

## Decision

The third option.

- **`ssh_login`** holds a way: its user, its place in the list (`position`, 0 to 7), its methods in order, the password
  and the one-time code secret (each an optional `secret` row of its own, deleted with the way) and a note. `ssh_user`
  keeps the name; its `logins`, secret and note columns go.
- **The data moves once, in the migration**: the user's password goes to the first way that asks a password, the one-time
  secret to the first way with `keyboard-interactive`, each to the first way when none does, and the note to the first
  way. No `secret` row is rewritten: a ciphertext is bound to its row id and its purpose, and the purposes stay
  `ssh_user.password` and `ssh_user.otp`.
- **A way keeps its identity through an edit.** The update sends the whole list in order; an entry with the id of a saved
  way keeps what that way stores (a secret left out stays, `null` removes it), an entry with no id is a new way, and a
  saved way left out is deleted with its secrets.
- **The revert refuses** while a user keeps two passwords or two one-time secrets: one column cannot hold both, and no
  secret is dropped silently.

## Consequences

- **Easier:** what each way needs is stored with it and shown with it.
- **Harder:** a secret shared by two ways of a user is typed and stored twice. Removing a way removes its secrets.
- **Revisit when:** a secret is wanted that belongs to the user whatever the way.

## Compliance

The migration holds the constraints and the trigger that deletes a way's secrets, and its tests cover the data it moves
and the refused revert. The resource service's tests cover that an update keeps, replaces and removes each secret of the
way it names, that an id of another user's way is refused, and that no answer but `revealSecret` holds a plaintext. A
violation looks like a secret kept on `ssh_user`, or a way whose secrets outlive it.

## Notes

- 2026-12-21: [ADR-062](./ADR-062-ssh-access-grows.md) lets a way name `gssapi-with-mic` and `hostbased`, which store no secret.
