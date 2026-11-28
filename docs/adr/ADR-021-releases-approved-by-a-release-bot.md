# ADR-021 — Releases are staged and approved by a release bot

**Status:** accepted · **Date:** 2026-11-27 · **Deciders:** owner · **Plan:** D13 · **Supersedes:** ADR-013 (only who approves a release) · **Superseded by:** ADR-027 (the bot could never be set up)

## Context

ADR-013 publishes `@thedoctorweb_agency/qpanel-common` to the private npmjs registry by staged approval: `yarn upload`
stages the release, then the owner approves it with a 2FA code. The first release (0.1.0, 2026-11-27) showed the cost:
every change a service needs from the library waits for the owner to be at a keyboard with an authenticator, and the
owner wants Claude to work through the plan without stopping. The owner asked that Claude be able to approve every
release itself.

Constraints that still hold: no npm token on GitHub (ADR-014), CI only on self-hosted runners, so no trusted
publishing (OIDC); direct `npm publish` with a granular token is removed by npm in January 2027, so staging stays.

## Options considered

1. **Keep owner approval** (ADR-013). Safest; blocks every release on the owner.
2. **`file:../qpanel-common` in the consumers, no publishing.** Works on this PC only: CI checks out one repo, so it
   would need a GitHub read credential for the private library on every runner, a build of the library before every
   install, and a re-lock of every consumer on every library change.
3. **The owner's own 2FA seed on disk.** Claude could approve, but the seed protects the owner's whole npm account,
   account changes included.
4. **A dedicated release bot account** whose 2FA seed lives on this PC. It can publish the organisation's packages
   and nothing else; the owner's account and its 2FA stay the owner's.

## Decision

Option 4. A separate npm user, the release bot, is a member of the `thedoctorweb_agency` organisation with publish
rights on its packages only, 2FA on. On this PC, two files in `~/.config/qpanel-release/` (directory 0700, files 0600,
never in a repo, never printed): `npmrc` with the bot's **stage-only** granular token, and `totp` with the bot's 2FA
seed. `~/.local/bin/qpanel-release <package dir>` refuses a dirty tree, a package outside `@thedoctorweb_agency`, or a
HEAD not tagged `v<version>`, then stages with the bot's token, computes the one-time code from the seed and approves.
Claude runs it after a release commit and its tag have passed every gate; no command Claude writes names the secret
files (the tool reads them, as npm reads `~/.npmrc`).

## Consequences

- A release no longer waits for the owner. The owner's own token in `~/.npmrc` is no longer needed for releases.
- The bot's 2FA is not a second factor any more: whoever controls the owner's user account on this PC can publish
  `@thedoctorweb_agency` packages, and nothing else, never as the owner. Every release still passes all gates and is
  tagged first; npm keeps the publish history.
- An organisation with private packages pays per member: the bot may be one more seat.
- Revoking is one step on npmjs: remove the bot from the organisation, or revoke its token.
