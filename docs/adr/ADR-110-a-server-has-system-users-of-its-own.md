# ADR-110 — A server has system users of its own, apart from its SSH users

**Status:** accepted · **Date:** 2026-12-27 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** ADR-109 · **Superseded by:** —

## Context

The owner asked to add users to a server with an optional password, an optional shell (`/bin/bash`, `/bin/sh`) and a note.
ADR-109 put the three on the SSH users. The owner meant something else: system users, a list of their own. An account of
the operating system need not log in over SSH at all (`www-data`, `postgres`), and an SSH user is a way into the server.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A table of system users beside the SSH users | An account that never logs in is recorded as what it is | An account that does both is listed twice |
| One list, with the ways to log in optional | One row for each account | Not what the owner asked for |

## Decision

The first option, the owner's choice.

- **`server_system_user`** holds an account of a server: its name, unique on the server, and optionally its shell, a note and its
  password, a `secret` row of purpose `system_user.password`, deleted with its user by a trigger. Not named `system_user`,
  a reserved word of PostgreSQL that an unquoted query would read as the session's user.
- **The name** follows the rule of an SSH user's (qpanel-common's `isSshUsername`), which every account name passes.
- **`ssh_user` loses** the shell, the note and the password of ADR-109. The migration refuses while one is filled: a
  password cannot move by itself, its ciphertext being bound to its purpose.

## Consequences

- **Easier:** service accounts are recorded with no way to log in invented for them.
- **Harder:** an account that also logs in over SSH is written in both lists.
- **Revisit when:** the two lists of a server are wanted as one.

## Compliance

The migration holds the unique names, the foreign keys and the trigger, and its tests cover them and both refusals. The
tests of the resource service and of the web app cover that a password is stored, replaced, removed and never answered. A
violation looks like a shell or an account password on an SSH user, or a secret that outlives its system user.
