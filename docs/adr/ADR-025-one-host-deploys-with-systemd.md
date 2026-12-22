# ADR-025 — One host per environment: tagged releases, systemd units, scripted deploys and key rotations

**Status:** accepted · **Date:** 2026-11-28 · **Deciders:** Claude, under the owner's standing instruction to decide defaults; the owner corrects · **Plan:** — (Phase 11) · **Supersedes:** — · **Superseded by:** [ADR-074](./ADR-074-no-staging-server.md) in part (the `staging` host)

## Context

`staging` and `prod` have to run somewhere on the LAN (ADR-020), without Docker, against the owner's PostgreSQL and
Redis (ADR-005). There are four Node services (two run their sources, one is built, ADR-004) and a static SPA served by
nginx (ADR-023). Every repository is private, as is the shared package. The master key is a file on the service host
(ADR-007) and the cookie keys are read by a service when it starts (ADR-006), so both rotations need restarts in a
known order. One person operates all of it.

## Options considered

| Option | Pros | Cons |
|---|---|---|
| **Runtime.** systemd units on the host | Already there; restart, logs, sandboxing; no daemon of its own | Units and users are set up by hand once |
| **Runtime.** A Node process manager | Familiar to Node projects | One more thing to install and update; weaker isolation |
| **Release.** A tag of the parent repo, cloned beside the running one, switched by a link | The tag pins every submodule; the previous release stays whole, so going back is one rename | A full clone and install per deploy; disk for several releases |
| **Release.** `git pull` in place | Small | A half-updated tree while it runs; no way back without rebuilding |
| **Release.** An artifact built in CI | The host needs no build tools or registry token | Needs an artifact store; runners never reach the LAN (ADR-014), so the host would still fetch |
| **Scripts.** Run by root from the release being deployed | Always match the release | The user who builds the release would write what root runs |
| **Scripts.** Run by root from a checkout of root's own | A compromised build cannot become root | The checkout is updated by hand |
| **Env.** `EnvironmentFile=` for services and tools | No script reads a secret; one format | systemd's syntax, not a shell's |
| **Env.** `.env` files in the release | As on a developer PC | Secrets inside every release folder, readable by the build |
| **Scale.** One instance of each service | Simple; the restarts are the only gap | A few seconds without each service at a deploy or rotation |
| **Scale.** Two instances behind nginx | No gap | Ports, units and upstreams doubled for one administrator |

## Decision

The first of each pair, and root's own checkout. The scripts are in [`ops/deploy/`](../../ops/deploy/README.md) and
[`ops/rotate/`](../../ops/rotate/README.md).

- **One environment per host** (`staging` or `prod`). Template units, the instance being the environment.
- **Users:** `qpanel` runs the services and the key commands; `qpanel-deploy` owns the code, fetches, installs, builds and
  migrates; root runs the ops scripts from `/opt/qpanel-ops` and Node from `/opt/qpanel-node`, both root's. Root writes,
  removes and runs nothing in a folder the deploy user can write to.
- **Releases:** `/opt/qpanel/releases/<UTC stamp>-<tag>` with a `current` link; the SPA as copies with a `dist` link; each
  link is moved by one rename. A tag `v<major>.<minor>.<patch>` of the parent repo, cloned over HTTPS with `gh` as the
  credential helper. The newest five releases are kept.
- **Deploy:** preflight, build as the deploy user, then switch; services restarted one at a time, each proved by
  `/health` and still up five seconds later; any failure after the switch puts the previous release back.
- **Migrations** run only with `--migrate`, before the switch. A release with new migration files is refused unless the
  operator says `--migrate` or `--skip-migrations`. No script reverts a migration.
- **Configuration:** `/etc/qpanel/<env>/`, root 600, written by the owner. A shared file and one per service; each unit
  removes what its service does not read. The migrator's URL is in a file of its own, read for a migration only.
- **Hardening:** no capabilities, no new privileges, a read-only system, no home, private `/tmp` and devices, a system
  call filter; only the resource service sees the key folder, none sees the env files. No
  `MemoryDenyWriteExecute`, which Node cannot run under.
- **Tools** (migrations, key commands) run `qpanel-db-setup` of the release in transient units that get the env file.
- **Master key rotation:** backup, add, backup, restart the resource service, rewrap, verify, and later retire, which
  asks the operator to state that the latest backup is offline.
- **Cookie key rotation:** logout, then refresh, then public; no second change while one is on some services only.

## Consequences

- **Easier:** a deploy and its way back are one command each; a release cannot change what root runs; a stolen release
  folder holds no secret; a rotation cannot be run out of order.
- **Harder:** every deploy and cookie rotation interrupts each restarted service for seconds. The operations checkout and
  the units are updated by hand. The host needs build tools, a read-only GitHub token and a read-only npm token. Control
  of `qpanel-deploy` is control of the code that reads the master key. After a migration that is not additive there is no
  way back but forward, or a restore that loses data.
- **Revisit when:** a restart's gap matters; a second host is added; releases are built elsewhere; the services reload
  keys without a restart; a KMS holds the master key.

## Compliance

`scripts/deploy-selftest.sh` and `scripts/rotate-selftest.sh`, run by the root `pre-push` hook and CI, against stand-ins:
refusals, order of restarts, rollback, no migration without the flag, ownership checks, the units' text, no secret in any
output or command line. A violation looks like: a service running as root or as the deploy user; a value written in a
unit; root running a script or a binary from a folder the deploy user can write to; a deploy from a branch; a key
command run with the migrator's URL.

## Notes

- 2026-11-28 — **Never run for real.** No deploy, first install, rollback or rotation has run on a host. The units passed
  `systemd-analyze verify`, and Node 26 ran under most of their restrictions in a transient user unit; they have never
  run as system units.
- 2026-11-28 — **Gaps of `qpanel-db-setup`**, listed in [`ops/rotate/README.md`](../../ops/rotate/README.md#gaps): no
  read-only status of either key set, no undo of a cookie key rotation, no `KEYGRIP_KEK` rotation.
- 2026-11-28 — **Open for the owner**, each with a default in place that the owner corrects:
  - **The hosts.** Which machine is `staging` and which `prod` (plan §8, question 5).
  - **Credentials on the host.** A GitHub login for root and one for `qpanel-deploy`, both read-only; the read-only npm
    token in the deploy user's `.yarnrc.yml`.
  - **Env files, certificate and firewall.** Their content; a firewall that closes 4141 to 4144 (three services listen
    on every interface).
  - **Key custody.** The age identities and the two offline places of the key ring backups (ADR-024).
  - **The first release tag** of the parent repo.
  - **Rotation schedule.** None is set.
- 2026-11-29 — **One user, one user namespace per unit** (code review). The four services run as `qpanel`, so a service
  could pass `InaccessiblePaths=` and `UnsetEnvironment=` through a sibling's `/proc/<pid>/root` and `environ`, and so
  read the master key. Every unit now sets `PrivateUsers=yes`: those reads need a capability in the sibling's namespace,
  which no service has. One system user stays. Signals are checked by user, not by namespace, and `SIGUSR1` opens Node's
  inspector, which runs any code sent to it: the units, the key commands and the ring check of the backup run Node with
  `--disable-sigusr1`. Proven on a developer PC (Linux 6.12, systemd 257) with `unshare -U` and transient **user** units:
  environment, root and memory of a sibling are refused, the inspector stays shut with the flag and opens without it, and
  Node 26 under a unit's restrictions still reads its own mode-600 file, others' world-readable files and a folder of a
  supplementary group, listens and resolves names. Never run as system units. Left by the shared user: a compromised
  service can signal, and so stop, the others. Separate users are the answer if that has to end.
- 2026-11-29 — **Three rules of a deploy** (code review). Migration files skipped with `--skip-migrations` stay on record,
  and later deploys are refused without `--migrate` or `--skip-migrations` until they are applied. A deploy is refused
  while the master key ring differs from the one last backed up, or none is on record. A unit's start limit is reset
  before each restart, so that a rollback can start the previous release after a crash loop.
- 2026-12-21 — **One user per service** ([ADR-066](./ADR-066-one-system-user-per-service.md)): `qpanel` is replaced by a user per unit, and
  the key folder and the key commands belong to the resource service's.
- 2026-12-21 — **No restart for a change of the cookie keys** ([ADR-065](./ADR-065-services-reload-the-keygrip-keys-while-running.md)):
  the services that read them reload them; only a new `KEYGRIP_KEK` restarts them, in the order above.
