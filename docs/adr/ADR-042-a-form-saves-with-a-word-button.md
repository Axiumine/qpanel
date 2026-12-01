# ADR-042 — A form saves with a button that says so, and closes with a cross at its head

**Status:** accepted · **Date:** 2026-12-01 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** [036](./ADR-036-actions-are-icon-buttons-and-notices-are-toasts.md), for a form's buttons only · **Superseded by:** —

## Context

ADR-036 made every action an icon button with a tooltip. In a form that left two small icons side by side at the foot,
at the left: one that saves and one that throws the typing away. On the login page it left one icon under the form's only
checkbox. The owner asked for the login button at the right with the word "Login" after its icon, then for the same in
every card: the cancel button at the top right, and the button that saves at the bottom right, with the save icon and the
word "Save". The owner also asked for arrows on every column header, for a bin wherever something is removed, and for a
shown password to hide again.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Icons alone, only moved | Keeps one rule | Not what the owner asked |
| A word on the button that saves, the cross apart at the head | The two answers cannot be mistaken, and the main one names itself | Two kinds of button |
| Words on every button | Readable without a pointer | Wide table rows; not what the owner asked |

## Decision

The second option.

- A form's submit is at the right of its foot: its icon, then one word. The word is "Save" in every card
  (`SaveButton`), "Login" on the login page and "Send link" on the email change, which saves nothing until the mailed
  link is opened. The accessible name begins with the word shown and says what is saved ("Save new server").
- It is `disabled` while it cannot be pressed: with no tooltip to read, it need not keep the focus.
- A form that can be left has a cross at the top right of its card, and no other cancel. A form held inside another has
  none of its own: the outer cross leaves both.
- Whatever removes something is a bin in the danger colour. Removing a stored secret is a bin on the line of its field.
  Unlinking is not removing, and keeps its broken chain.
- Every column header shows arrows, both ways while the table is not sorted by it. A column of buttons has no header
  to see. This completes ADR-037.
- A password shown in a field, like a revealed stored secret, hides again after 30 seconds; hiding it by hand drops
  that count.

Every other action stays as ADR-036 says.

## Consequences

- **Easier:** every form is left and saved from the same two corners, and the button that writes says so.
- **Harder:** three kinds of button show a word (a popup's action, a form's submit, the email change's), so a new action
  has to be told apart from them: anything else uses `IconButton`.
- **Revisit when:** the owner asks for words on another button, or the cross at a card's head is too far from a long
  form's foot.

## Compliance

The web app's tests check each form's two buttons (place, icon, word, accessible name), each table's headers and the
30 seconds. A violation looks like a form with a cancel button at its foot, a header with no arrows or a minus that
removes something.
