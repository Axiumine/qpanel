# ADR-051 — Jobs of the public repositories run only on hardened runners

**Status:** accepted · **Date:** 2026-12-14 · **Deciders:** owner (no dedicated CI machine, 2026-12-14); Claude for the mechanism, under the standing instruction to decide defaults · **Plan:** Phase 19 · **Supersedes:** — · **Superseded by:** [ADR-056](./ADR-056-no-dedicated-runner-group.md) in part (item 2, the runner group); [ADR-061](./ADR-061-the-runner-has-no-network-guard.md) in part (the egress guard of item 1, the LAN and loopback checks of item 5); [ADR-073](./ADR-073-dependabot-pull-requests-run-without-approval.md) in part (item 3, Dependabot's approval); [ADR-114](./ADR-114-ci-runs-on-runner4-a-server-of-its-own.md) in part (no dedicated CI machine)

Amends ADR-014 (CI on the owner's self-hosted runners only) and records what ADR-044 (the repositories are public) left open.

## Context

ADR-014 kept CI off GitHub-hosted machines because installing a private package needed an npm token that must not live on GitHub. That token is gone (ADR-045, ADR-048), and all eight repositories are public (ADR-044). The runners were never made to run a stranger's code (S-02, S-03):

- The org runner is a plain systemd unit on the owner's workstation, run by user `runner`, **a member of the `docker` group** (root on the host) and with no sandbox. From a job one can read the 111 world-readable `.env` and `.npmrc` files of other projects under `/media/nvme/Dev`, reach the loopback services of the host (PostgreSQL, Redis, Aximem, Axiworker) and the whole LAN.
- The org has one runner group, `Default`: every repository, public repositories included, no workflow restriction. A pull request that edits `runs-on` can pick any runner of the org, among them one with the labels `secure`, `cla-ci` and `android-build` that is not ephemeral and serves another public repository with a database secret.
- Dependabot's pull requests run on those runners with no approval.

The owner's rules (2026-12-14): there is **no dedicated CI machine**, a pull request from outside the Axiumine team needs an Axiumine developer's approval, and the cost of a second machine is not accepted.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| GitHub-hosted runners | Nothing to harden: a fresh VM per job, free for public repositories | Reverses ADR-014 (needs the owner's word); the mutation jobs get 4 cores and at most 6 hours, so the web app's (233 minutes today) must be sharded |
| A dedicated CI machine | Clean | The owner refused it |
| Harden the existing runners in place | Nothing new to buy; keeps the gates as they are | Rootless Docker under a hardened unit is the hard part |
| Do nothing and trust the approval rule | Nothing to build | A merged pull request or a compromised dependency still runs as `runner` with Docker |

## Decision

The third option, with the second row as the fallback if rootless Docker cannot be made to run the gates (services containers, Qodana).

1. **One installer per runner host** (`ops/runner/`, modelled on aximem's `install-runner.sh` and `aximem-ci-runner.service`), run by the owner with `sudo`:
   - rootless Docker for user `runner`, so that the `docker` group (root on the host) is not needed, then `gpasswd -d runner docker`;
   - a hardened systemd unit: no supplementary group, `ProtectSystem=strict`, a private `/tmp`, `/media`, `/mnt`, `/srv`, `/var/backups` and `/var/lib/docker` inaccessible;
   - an nftables egress guard keyed on the runner user: the internet only; no LAN range and none of the host's loopback services (5432, 6379, 8020, 8090 and the rest);
   - the work folder emptied after each job.
2. **A runner group `public-ci`** holds only the hardened runners and may serve public repositories. `Default` is set to `allows_public_repositories: false`, so a runner that is not hardened is out of every public repository's reach whatever a pull request writes in `runs-on`. Other public repositories that use those runners today (`cla-gate`, with its database secret) get a group of their own.
3. **A pull request from outside the team waits for an Axiumine developer**: fork pull requests already do (`all_external_contributors`, org and repositories); every `pull_request` run of the eight `gates.yml` also waits in the reviewer-gated environment `pr-approval`, which covers Dependabot's.
4. **`chmod o-rwx` on the env files under `/media/nvme/Dev`** (they belong to `gio`, no `sudo`), on the owner's word.
5. **A CI job proves it**: `/media`, the LAN and the loopback services answer nothing from a job, and the gates still pass with rootless Docker.

## Consequences

- **Easier:** a job of a public repository cannot read another project's files, cannot become root and cannot reach the LAN or the host's own services, so a poisoned pull request or dependency is contained to the runner's own folder.
- **Harder:** rootless Docker (a user namespace, `slirp4netns` or `pasta`, no privileged ports) and a guard that must still let a job reach the service containers it starts itself on loopback. The installer is the one place that knows both.
- **Revisit when:** rootless Docker cannot run the gates (then GitHub-hosted runners, with the owner's word), or a dedicated machine exists.

## Compliance

`gh api orgs/Axiumine/actions/runner-groups` shows `Default` with `allows_public_repositories: false` and `public-ci` holding the hardened runners; `id runner` shows no `docker` group; the CI check of item 5 passes on every push.

## Notes

- 2026-12-14: written with Phase 19 of the fix plan. The installer and the org changes need the owner's `sudo` and approval; until then the runners are as they were, and the exposure is the one S-02 and S-03 describe.
- 2026-12-14: the installer is written and not yet run: `ops/runner/` (`install.sh`, `guard.sh`, `job-completed.sh`, `prove-isolation.sh`, `README.md`), tested without the real machine by `scripts/runner-selftest.sh`. The owner runs it with `sudo` (`--dry-run` first), then the runner group and `chmod` steps of its README; item 5's CI job is wired after that. Two points to check on the machine: whether the gates' Redis cluster (`docker run --network host`) works under rootless Docker, and that a job can still not reach what `/media` holds through the rootless daemon's namespaces (the file modes of item 4 are the real barrier).
- 2026-12-15: ADR-054 amends the guard for one case: a named LAN endpoint (one address, one port), asked by the CLA repository's CI, decided by the owner. The rest of the LAN stays refused.
- 2026-12-21: ADR-061 removes the network guard. The rest of the hardening stands.
