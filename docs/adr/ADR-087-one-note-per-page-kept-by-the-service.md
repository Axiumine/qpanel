# ADR-087 — One note per page, kept by the service

**Status:** accepted · **Date:** 2026-12-26 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

The owner asked for a Note button on every page, opening a floating, resizable popup on squared paper, saved or closed without
saving by two small icons, with a dot after the word "Note" when there is a note. The web app keeps nothing in web storage
(`qpanel-admin`, lint and Semgrep rules), so a note that survives a reload has to be kept by the service.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| One note per page path, in PostgreSQL | a note says something about what is on screen; one table, no foreign key | a deleted record leaves its note behind |
| One notepad for the whole panel | smallest | "a note on every page" would be the same text everywhere |
| Notes in the browser | no service change | web storage is banned; lost with the browser |

## Decision

One note per page, keyed by the page's path, in the table `page_note` (`qpanel-db-setup` 0.21.0), read and written with
`pageNote` and `savePageNote`. A note saved blank is deleted. The pages shown before signing in have no note.

## Consequences

- **Easier:** any new page has its note with no work: the button is in the app shell.
- **Harder:** nothing removes the note of a deleted record. A renamed route loses sight of the notes of the old path.
- **Revisit when:** notes need a history, a search, or one shared notepad is wanted beside them.

## Compliance

A note is free text stored as it is: it never holds what belongs in `secret` by design of the app, and it is never logged.

## Notes
