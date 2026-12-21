# ADR-064 — The admin is mailed about domains about to expire

**Status:** accepted · **Date:** 2026-12-21 · **Deciders:** owner (the parallel delivery of 2026-12-21); Claude for the details, under the standing instruction to decide defaults · **Plan:** — · **Supersedes:** — · **Superseded by:** —

## Context

A domain's `expires_on` is shown, but only to who opens the page. A domain that expires unnoticed takes a client's site and mail with it.
The resource service already has a mailer, and the services run as systemd units on one host (ADR-025).

## Options considered

| Option | Pros | Cons |
|---|---|---|
| A timer inside the resource service | No new unit | The service restarts at every deploy and rotation; two instances would send twice |
| A command run daily by a systemd timer | One run, one exit status, visible in the journal; a missed day is made up | One more unit and user |
| Record the reminder before sending | Never sends twice | A refused mail is recorded as sent and never retried |
| Record it after the mail was accepted | A failed mail is retried | A crash between the two sends it again |

## Decision

A command of the resource service, `node src/cli/domainReminders.mts`, run once a day by `qpanel-domain-reminders@<env>.timer` as its own
user (ADR-066), and recorded after the mail was accepted: a repeated reminder costs less than a lost one.

- One message to the admin's address lists the domains that expire within 30, 7 or 1 days (by the UTC date) and were not reported yet for
  that threshold. Expired domains are not listed.
- `domain_reminder` keeps one row per domain, expiry date and threshold, so a renewed domain starts over, and a run that was missed reports
  every passed threshold once.
- It connects as the app role, opens no Redis and no port, and reads no master key. The mail holds domain names, dates, registrar and
  auto-renew, and no secret. It prints counts and error codes only.
- Exit 0: nothing to send, or sent and recorded. Exit 1: the mail was not accepted, nothing recorded. Exit 2: the run could not be done.

## Consequences

- **Easier:** an expiry reaches the admin without opening qPanel.
- **Harder:** it needs the mail settings, so a host without mail has none; a failing timer is seen only by who looks at the host
  (`systemctl --failed`).
- **Revisit when:** clients are to be mailed, or a failed unit should alert somebody.

## Compliance

The resource service's tests use a fake mailer and cover the thresholds, the record after acceptance and the exit codes.
`scripts/deploy-selftest.sh` holds the unit's and the timer's text. A violation looks like a reminder recorded before the mail, or a unit
that can read the key folder.

## Notes

- 2026-12-21: no real mail was sent while this was built, and the unit has never run on a host.
