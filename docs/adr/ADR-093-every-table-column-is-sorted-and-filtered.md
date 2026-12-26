# ADR-093 — Every data column of every table is sorted and filtered

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

The owner asked that every column of every table of the panel can be sorted and filtered. Sorting was already there on most
columns; filtering existed only as a search box and a few pickers per list. The tables are of two kinds: lists the resource
service pages (registrars, clients, domains, datacenters, datacenter providers, servers, database instances, the audit log),
where the SPA holds one page, and tables whose rows the SPA holds in full (accounts and database users, a subdomain's services,
the statistics tables, the nodes of an instance).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Filter in the browser everywhere | one implementation | a paged list would filter one page only, which is wrong |
| A generic filter argument (`[{ column, operator, value }]`) | one input type for every list | column names and operators come from input; values lose their type |
| One typed `filter` input per list, mapped to SQL in code; the browser filters the tables it holds in full | typed by the schema, parameterized, no name from input | a field per column in each service module |

## Decision

The third option.

- Each paged list takes `filter: XFilter`, one field per column, applied together with `search` and the list's other arguments
  (the audit log adds the fields to its `AuditEventFilter`). Each `*SortField` enum covers every column.
- A text matches anywhere in the value, ignoring case; an enum or a boolean exactly; a date is a range of UTC days and a number
  a range, both ends included. A row with no value is outside every range.
- Every value is a parameter and every column is chosen in code. **No column is filtered or sorted by a secret value**: of a
  stored password only whether there is one.
- Under the headers of every table is a row of fields named "Filter <column>". A list asks the service once the typing pauses,
  from page 1; a table with all its rows filters as typed. Columns of buttons have neither sort nor filter.
- The servers table shows the ISO image in a column of its own, before the name: inside the name's cell it could be neither
  sorted nor filtered.

## Consequences

- **Easier:** finding a row by any value shown; a new list copies the shape (`narrowByFilter`, `toFilterInput`).
- **Harder:** a new column is a sort value and a filter field in the service and the same two in the SPA.
- **Revisit when:** a list grows enough that `ILIKE '%…%'` on an unindexed column is too slow.

## Compliance

A table column that shows data has a sort and a "Filter <column>" field. A violation: a column name or SQL fragment built from
input, a filter on a secret, or a paged list filtered in the browser.

## Notes
