# ADR-035 — Copying a stored password is a reveal, and the clipboard receives it

**Status:** accepted · **Date:** 2026-11-30 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

Stored passwords are masked until revealed, and `revealSecret` is the only operation that returns one (ADR-007). The
connection outputs are built in the browser (ADR-010). Copy took the text on the screen, so a masked connection string
reached the clipboard with `********` where the password belongs. The owner needs to copy it with the real password.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Copy what is shown; reveal first to copy the real value | Plaintext leaves the service only on an explicit reveal | Two presses, and the password must be on screen to be copied; a masked copy looks like it worked |
| Copy asks `revealSecret` itself and writes the result to the clipboard; the screen stays masked | One press, and the password is never shown | The clipboard gets a password nobody looked at |
| A separate operation for copies | The audit log tells a copy from a reveal | A second operation that returns plaintext |

## Decision

The second option.

- A stored password, alone or inside a connection output, is copied with its real value. While it is masked, Copy calls
  `revealSecret`: the audit row `secret_revealed` and the rate limit apply as to any reveal.
- While it is shown, Copy takes the shown value and calls nothing.
- When the value cannot be had, nothing is copied, never the mask. A credential with no stored password copies the mask in
  a connection output and says to replace it.
- The web app holds the value only in that call, on its way to the clipboard: not in state, a cache, a log, a URL,
  storage or a toast.
- The web app does not clear the clipboard afterwards.

## Consequences

- **Easier:** a copied connection string works as it is pasted.
- **Harder:** the password reaches the operating system's clipboard, where other programs and clipboard history tools can
  read it, and stays there until something replaces it. The audit log does not tell a copy from a reveal. Copies count
  against the reveal limit (about 30 a minute).
- **Revisit when:** the audit log must tell a copy from a reveal, or the clipboard must be emptied after a while.

## Compliance

The web app's tests cover that a masked copy calls `revealSecret` once, writes the rebuilt text, leaves the screen masked,
and writes nothing when the call is refused. A violation looks like a second operation that returns plaintext, a copy that
writes the mask for a stored password, or a revealed value kept outside the call.
