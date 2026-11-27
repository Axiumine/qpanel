# ADR-020 — qPanel runs on the LAN only

**Status:** accepted · **Date:** 2026-11-27 · **Deciders:** owner · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

qPanel is a credential vault for one admin (ADR-007, ADR-008). Where it is hosted decides who can reach its
login page, and ADR-016 accepted a datastore link without TLS only on the condition that every datastore and
service stays on the owner's LAN. Until now the docs said "LAN" for the datastores and left the services and the
edge (nginx, Phase 11) undecided: staging and production were "to be decided".

## Options considered

| Option | Pros | Cons |
|---|---|---|
| Reachable from the internet, behind nginx | Works from anywhere without a VPN | The login page and the vault are exposed to every scanner and brute-force attempt; certificates, DNS and a hardened edge become a requirement |
| LAN only: a PC or a server of the LAN, never exposed to the internet | The attack surface is the LAN; no public DNS or certificate authority needed; ADR-016 keeps holding | Remote access needs a VPN |

## Decision

qPanel runs on a PC or a server of the owner's LAN and is **never exposed to the internet**: no port
forwarding, no public DNS record, no public reverse proxy or tunnel service in front of it. This holds for every
environment (`dev`, `test`, `staging`, `prod`). Reaching it from outside would need a VPN that makes the client
part of the LAN; that is not part of this decision.

## Consequences

- **Easier:** the edge has no public traffic to defend against; ADR-016 (no TLS between the services and the
  datastores) stays acceptable, because its condition, that every datastore and service stays on the LAN, is now
  a rule.
- **Harder:** nothing outside the LAN can reach the panel, including a monitoring service or a mail webhook;
  outbound traffic is still needed (SocketLabs for the email change, the npm registry for installs, Sentry if
  enabled).
- **Phase 11:** nginx serves the LAN. It still terminates TLS (HTTPS only, `Secure` cookies, HSTS, CSP) and rate
  limits, because a LAN host can still sniff or guess; only the certificate source changes, to be fixed in Phase 11 (a
  certificate for a LAN name, not one that needs the host to be reachable from the internet).
- **Not changed:** the setup token (a LAN host could otherwise claim the first run), login rate limits and the
  audit log stay as designed.
- **Revisit when:** any datastore or service has to leave the LAN, or the owner wants the panel reachable
  without a VPN. Then ADR-016 is reopened first: TLS to the datastores becomes mandatory.

## Compliance

No `nginx/` server block listens on a public address, no router rule forwards to the host, and no public DNS
name points at it. `docs/architecture.md` and `docs/security.md` say LAN only.
