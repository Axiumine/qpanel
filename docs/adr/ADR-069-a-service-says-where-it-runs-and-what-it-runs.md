# ADR-069 — A service says where it is reached, which version it runs and where its source is

**Status:** accepted · **Date:** 2026-12-22 · **Deciders:** owner (every open todo, wave 2 of the delivery); Claude for the details, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

A service records its subdomain, server, port and price. Its address, the version it runs and its repository lived in notes, where nothing
can open a link or compare a version.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Notes | Nothing to build | No link, no check, and a token pasted into a URL stays in clear |
| Three optional text fields with a shape rule each | A link to click, a version to read, refused secrets | A migration and a release of three packages |

## Decision

The second option: `service.url`, `service.version` and `service.repository_url`, all optional.

- `url`: `http` or `https`, with a host and no user name (a user name there is as often a token) and no password, at most 2048 characters.
- `version`: 1 to 100 characters, no control character. It is free text: nothing checks that it exists.
- `repository_url`: `http`, `https`, `ssh` or `git@host:path`, with no password, and no user name in an `http` or `https` one, at most 2048.

`qpanel-common` holds the rules (browser-safe), the service and the web app apply them, and the database constraints take what they take.

## Consequences

- **Easier:** the way to a service and to its source is one click from its page.
- **Harder:** the fields are read in clear and shown as links, so the rules that keep secrets and other schemes out must stay.
- **Revisit when:** versions are to be compared with what is running.

## Compliance

The library's tests cover each refusal and the migration's tests the constraints. A violation looks like a `javascript:` address, or a
password in one of the three columns.
