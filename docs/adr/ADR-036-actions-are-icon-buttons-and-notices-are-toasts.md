# ADR-036 — Every action is an icon button with a tooltip, and a notice is a toast

**Status:** accepted · **Date:** 2026-11-30 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** [042](./ADR-042-a-form-saves-with-a-word-button.md), for a form's buttons only

## Context

The web app's buttons carried words, and its notices ("Password copied.") were lines on the page. The owner asked that
every button, copy buttons included, be an icon whose tooltip describes the action, that every password field can show
and hide its value, and that notices appear as toasts.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Buttons with words | Readable without a pointer | Wide table rows; not what the owner asked |
| Icon buttons with an accessible name and a tooltip; navigation and data keep their words | Compact and the same everywhere | An icon's meaning needs a tooltip or habit |
| Icon and word together | Readable | Not what the owner asked |

## Decision

The second option.

- Every action is one `IconButton`: a label (action, object and, in a row, the item) as its accessible name, and a
  tooltip that says the action and the object. A switched-off button is `aria-disabled`, so its tooltip can still be read.
- Words stay where the text is data or navigation: the side menu, tabs, sortable column headers, names that link to their
  page, links inside a sentence, and the choices of the expiry filter.
- A popup is closed by a cross at its top right, where focus starts. Its one action button has an icon and its word
  (a bin and "Delete").
- Every password input has a button that shows and hides it. A value the admin cannot edit where it is shown is plain
  text, never a read-only input: a stored password is masked text with a reveal and a copy button beside it.
- A button that copies a box of text, or a field, sits inside it.
- What was done, or could not be, is a toast. The refusal of a form and the message under a field stay on the page. A
  toast never holds a secret or a service's text.
- Tooltips and toasts are Radix primitives that add no `<style>` or `<script>` element, so the edge's
  Content-Security-Policy stays (ADR-023). Icons are inline SVG.

## Consequences

- **Easier:** short rows, and one component to change.
- **Harder:** a new action needs an icon, a label and a tooltip. A touch screen has no hover, so there a button is read
  from its icon alone.
- **Revisit when:** qPanel is used on touch screens.

## Compliance

The web app's tests check each button's icon, label and tooltip and each popup's two buttons; a lint rule refuses a
password input outside the one password component. A violation looks like a button with words for an action, a disabled
button whose tooltip cannot be read, or a toast that carries a secret.
