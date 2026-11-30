# ADR-037 — Every table sorts by any column, several columns at once

**Status:** accepted · **Date:** 2026-11-30 · **Deciders:** owner asked for it, Claude chose the details · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

The lists sorted by one column, chosen among a few, and the other tables by none. The owner asked to order every table on
any column, and on several columns at once. Lists are paged by the resource service, so the browser holds only one page.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| The service sorts paged lists by a list of keys; the web app sorts the tables whose rows it holds | The order covers every row of a list | Each sortable column is an enum value and SQL in the service |
| The web app sorts what is on the page | No change in the service | A sorted page of an unsorted list misleads |
| Load every row and sort in the web app | One place sorts | Paging is lost, and every list grows without bound |

## Decision

The first option.

- Every paged list, the audit log included, takes `sort`: a list of `{ field, direction }`, applied in order. Without it
  the list keeps its own order. A field named twice is refused. A row with no value comes last in either direction, text
  compares without case, and the id breaks the remaining ties.
- A field is a value of an enum of that list, mapped to SQL in the service's code. No column name, direction or SQL comes
  from input.
- Every column that shows data can be sorted; button, icon and details columns cannot.
- A click on a header sorts by that column alone: ascending, descending, then the table's own order. Shift+click adds the
  column after the others, then reverses it, then drops it. Headers show the direction and, with several, the priority.
- A table that holds all its rows (instance nodes, statistics) sorts in the browser. Total rows stay at the bottom, and
  the saved order of the nodes, which the connection outputs use, never changes.

## Consequences

- **Easier:** one rule and one header component for every table.
- **Harder:** a new column needs an enum value, its SQL, a release of the schema copy and its tests. Shift+click needs a
  keyboard or a pointer with a Shift key.
- **Revisit when:** a list grows enough that sorting on a computed column (datacenters, node count) is slow.

## Compliance

The service's tests cover every field in both directions, rows with no value, several keys and a repeated field. The web
app's tests cover the click rules on every table. A violation looks like a data column without a sort, a page sorted only
in the browser, or a sort built from a string of the request.
