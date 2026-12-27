# ADR-107 — A choice of yes or no is a switch

**Status:** accepted · **Date:** 2026-12-27 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

The web app drew every choice of yes or no, and every group of several choices, as a checkbox. The owner asked for switches
in all the application.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A native checkbox with `role="switch"`, drawn as a switch by CSS | the form library, the keyboard and the label stay as they are; no new package | the look is ours to keep |
| `@radix-ui/react-switch` | ready-made behaviour | a new package; a button, so every field bound with `register` has to be rewired |

## Decision

The first. `SwitchField` replaces `CheckboxField`; `src/styles.css` draws the track and the thumb, and gives the browser's own
box back under forced colours.

## Consequences

- **Easier:** one look for every choice of yes or no.
- **Harder:** a screen reader says "switch", also in a group of several choices.
- **Revisit when:** a control has a third state (some of a list chosen), which a switch cannot show.

## Compliance

The app has no `type="checkbox"` outside `SwitchField`, and tests find these controls by the role `switch`.
