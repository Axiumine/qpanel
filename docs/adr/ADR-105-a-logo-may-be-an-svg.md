# ADR-105 — A logo may be an SVG

**Status:** accepted · **Date:** 2026-12-27 · **Deciders:** owner · **Plan:** — · **Supersedes:** ADR-084 in part (its "no SVG") · **Superseded by:** —

## Context

The admin uploads three kinds of picture: a registrar's icon, a datacenter provider's logo and an ISO image's picture. Each was a
PNG, JPEG or WebP of at most 128 KB. SVG was refused because it can carry script. Most logos a company publishes are SVG files,
and the owner asked to upload them.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Store the SVG as sent, draw it through `<img>` only | a browser runs no script and loads nothing from an SVG in an `<img>`; no new package; the file is unchanged | the database holds content that can carry script, so every future client has to keep to `<img>` |
| Sanitise the SVG on the server | stored files carry no script | a new XML parser and sanitiser to keep up to date; a logo may come out different |
| Turn the SVG into a PNG in the browser | nothing changes on the server | no longer a vector; 128 KB is reached sooner |

## Decision

The first. The service accepts `image/svg+xml` when the content starts with an `<svg>` root (after an XML declaration, comments
and a DOCTYPE with no internal subset) and stores the bytes as sent. The web app also refuses a file `DOMParser` does not read as
an SVG document, and never cuts one to a square: `object-contain` fits it in. The 128 KB limit is the same.

## Consequences

- **Easier:** a company's own logo file can be uploaded as it is.
- **Harder:** a picture that is not square shows smaller than a cut one would.
- **Revisit when:** a picture has to be drawn by anything but an `<img>` (inline SVG, `<object>`, a link that opens it, an
  endpoint that serves it as a file, an e-mail), or another person can upload one. Sanitise it first.

## Compliance

The web app draws these three pictures through `<img>` only: no `innerHTML`, `<object>`, `<iframe>` or `<embed>` of them. The
Content-Security-Policy stays as it is (`script-src 'self'`).
