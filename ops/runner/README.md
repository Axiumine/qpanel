# Hardened CI runners

Makes the **existing** GitHub Actions runner of a host safer to run jobs of public repositories, in place
([ADR-051](../../docs/adr/ADR-051-public-repositories-run-only-on-hardened-runners.md), findings S-02, S-03 and S-10 of the fix
plan). A job of a public repository then cannot read the owner's other projects and cannot become root. It **can** reach the LAN and
the host's own services: the runner has no network guard
([ADR-061](../../docs/adr/ADR-061-the-runner-has-no-network-guard.md)). One installer per runner host, run by the owner with `sudo`.

⚠️ **Written and tested without the real machine.** The self-test (`scripts/runner-selftest.sh`) proves the installer's files and
the hooks; nothing in it starts systemd, rootless Docker or the real runner. The first real `install` is the test of those: do it
with `--dry-run` first, read the output, and keep `rollback` at hand.

| File | What it does | Runs |
|---|---|---|
| `install.sh` | `install`, `rollback`, `status` | on the runner host, as root |
| `job-completed.sh` | after each job: stops the leftovers, then empties the runner's work folder | installed to `/usr/local/libexec/qpanel-runner/`, run by the runner |
| `stop-leftovers.sh` | stops what a job left running in the cgroup of the runner service | installed there too, run by the hook |
| `prove-isolation.sh` | the check of ADR-051 item 5, from inside a job | in a CI job; `--selftest` runs it against fakes |
| `systemd/` | the rootless Docker user unit, the drop-in template | copied or rendered by `install.sh` |

## What it does

1. **Rootless Docker** for the runner user: `loginctl enable-linger`, a user unit `qpanel-runner-docker.service` (in
   `/etc/systemd/user`, root's), `DOCKER_HOST` of the runner set to `/run/user/<uid>/docker.sock`. It checks that `docker info` says
   `rootless`, **then** `gpasswd -d runner docker`, then that `id runner` no longer lists the group.
2. **A drop-in** `/etc/systemd/system/<unit>.d/10-hardening.conf` (the vendor unit is not touched): no new privilege, no capability,
   `ProtectSystem=strict`, only `/home/runner` visible and writable (`/home` is an empty read-only tmpfs otherwise), a private
   `/tmp` and `/dev`, `/media /mnt /srv /var/backups /var/lib/docker /root` and the sockets that would let a job out inaccessible,
   the kernel's tunables, modules and logs protected, and `RestrictAddressFamilies`. The runner's programs and credentials and the
   tools of the gates are read-only inside the home. An `ExecStartPre` refuses to start the runner while the user is in a group that
   is root on the host (`docker`, `sudo`, `wheel`, `root`, `adm`, `disk`, `lxd`, `libvirt`).
3. **The tools the gates need, on the runner's PATH** (the Release runs fail at "Gate 1 - SAST" with exit 127 today): `semgrep`
   pinned (`pipx install semgrep==1.190.0`) and `trivy` pinned (0.76.2, from the official release, SHA-256 checked) in
   `/home/runner/.local/bin`, which the drop-in's `PATH` and the runner's `.path` file put first. The semgrep pin follows the owner's
   decision of 2026-12-19: the latest release (1.190.0) everywhere, see "Updating semgrep".
4. **The work folder is emptied after each job** by `job-completed.sh` (`ACTIONS_RUNNER_HOOK_JOB_COMPLETED`): the checkout, the
   downloaded actions and the tool cache, which a later job would otherwise run. It refuses to delete anything it cannot prove is the
   runner's own work folder. Before that it runs `stop-leftovers.sh`: a process that detached from the runner, or a tool that ignored
   the cancellation of its job, keeps its memory and leaves the next job in a service already at its limit, whose worker is then killed
   before it reads its job (seen on 2026-12-21, on a runner outside this repository). The script stops only the processes of the
   `actions.runner.*.service` cgroup it runs in, never the runner's own, and elsewhere it does nothing.

It never touches another runner: it refuses `--unit`/`--runner-user` that look like Aximem's, a unit that does not run
`runsvc.sh` as the runner user, and any file at its paths that does not carry the marker `qpanel-runner-managed`.

## No network guard (ADR-061)

Until 2026-12-21 the installer also loaded an nftables egress guard and set an IP filter on the runner unit. The owner removed both:
a job reaches the Internet, the LAN and the host's own services, as any program of that user does.

**On a host that still has the guard**, run `install` again (with `--dry-run` first). It does, in this order:

1. rewrites the drop-in of **every** `actions.runner.*.service` that has one of the installer's, then `systemctl daemon-reload`;
2. lifts the IP filter of the running units (`systemctl set-property --runtime <unit> IPAddressAllow=any`; it lasts until the next
   boot, and by then no filter is left);
3. disables and stops `qpanel-runner-guard.service`, deletes the table `inet qpanel_runner_guard` if it is still loaded, and removes
   `guard.sh`, the guard unit and `guard.conf`, each only if it carries the installer's marker.

No runner is restarted or stopped for this. A runner that was already down (the guard failed) stays down: start it with
`systemctl start <unit>`. `--lan-cidr`, `--allow-lan-endpoint`, `--allow-host-port`, `--host-service-port` and `--dns` belonged to
the guard: they are accepted and ignored, so an older command still works.

## Before you run it

On the runner host: `pipx`, `curl`, `docker-ce-rootless-extras`, `uidmap`, `slirp4netns`, `dbus-user-session`, a
`/etc/subuid` and `/etc/subgid` line for the runner user (65536 ids), and user namespaces enabled. `install` checks all of it and
lists what is missing before it changes anything.

The runner must be configured (its `.runner` file is how the installer finds the work folder).

## Install

The trivy checksum is required while trivy is not installed at the pinned version: take it from the release's own file, and the
installer refuses a wrong one.

```bash
# the checksum of the pinned trivy archive
gh release download v0.76.2 --repo aquasecurity/trivy --pattern 'trivy_0.76.2_checksums.txt' --output - | grep 'Linux-64bit.tar.gz'

# 1. what it would do; nothing changes
sudo ops/runner/install.sh install --trivy-sha256 <sha256> --dry-run

# 2. do it
sudo ops/runner/install.sh install --trivy-sha256 <sha256>
```

Options worth knowing (all in the header of `install.sh`):

| Option | Use |
|---|---|
| `--hide-path PATH` | repeatable: another folder the runner must not see (`/var/lib/qpanel` on a deploy host) |
| `--unit`, `--runner-user` | default: the one `actions.runner.<org>.<name>.service` the host has, and `runner`. With several units: the first that already has the installer's drop-in; with none hardened yet, pass the name |
| `--no-restart` | write everything, restart the runner later yourself |
| `--writable-runner` | see "Updating the runner" |
| `--skip-tools` | do not install semgrep and trivy |

The runner is restarted at the end, unless a job is running (then it says so and leaves the restart to you) or the run only removed
the network guard. A running job is never killed by the installer.

Run it again after any change of option: it is idempotent, rewrites only what changed and backs up what it replaces. Give it every
option of the earlier run again: the drop-in is rewritten from the flags, and one that is missing is taken out.

**Several runners on one host:** one run rewrites the drop-in of every unit that already has the installer's, each from its own
unit file (user, runner folder) and all with this run's `--hide-path` and `--writable-runner`. The `.path` file, the tools, rootless
Docker and the restart are those of `--unit` and `--runner-user` only; restart the other units when they are idle. To harden a unit
for the first time, name it with `--unit`.

## What changes on the machine

| Where | What | Undone by `rollback` |
|---|---|---|
| `/usr/local/libexec/qpanel-runner/` | `job-completed.sh`, `stop-leftovers.sh` (root's, the runner cannot edit them) | removed |
| `/etc/systemd/system/<unit>.d/10-hardening.conf` | the drop-in | removed |
| `/etc/systemd/user/qpanel-runner-docker.service` | rootless Docker, enabled for the runner user | disabled, removed |
| linger of the runner user | so that the user's manager and its daemon run with nobody logged in | disabled, if the installer enabled it |
| group `docker` of the runner user | taken out (`gpasswd -d`) | put back (`gpasswd -a`) |
| `/home/runner/actions-runner/.path` | the tool folder first | restored |
| `/home/runner/.local/bin`, `.local/pipx` | semgrep and trivy | **kept** |
| `/home/runner/.local/share/docker` | the rootless daemon's images and containers | **kept** |
| `/var/backups/qpanel-runner/` | the manifest and a copy of every file it replaced | kept |

## Verify it

```bash
sudo ops/runner/install.sh status
sudo systemctl status actions.runner.Axiumine.example-runner.service
id runner                                                       # no docker group
sudo systemctl show actions.runner.Axiumine.example-runner.service -p ProtectSystem -p NoNewPrivileges -p InaccessiblePaths
```

Then the proof from inside a job, which is the only one that sees what a job sees. Wire it into a workflow of the root repository:

```yaml
  isolation:
    runs-on: [self-hosted, Linux, X64]
    steps:
      - uses: actions/checkout@<the pinned SHA the other workflows use>
      - name: A job cannot become root or read other projects
        run: ops/runner/prove-isolation.sh
```

It prints PASS or FAIL for every check and exits non-zero on one FAIL. It checks no network.

## Roll back

```bash
sudo ops/runner/install.sh rollback --dry-run     # what it would undo
sudo ops/runner/install.sh rollback               # the last install
sudo ops/runner/install.sh rollback --all         # every install in the manifest
```

It puts the docker group back, removes the drop-in, the units and the hooks, restores `.path` and restarts the units whose
drop-in it changed (and `--unit`). Semgrep, trivy and the rootless daemon's data stay. If the runner does not start after an install,
`journalctl -u actions.runner.Axiumine.example-runner.service -n 50` names the line, and `rollback` is the way back.

A rollback never brings the network guard back, neither its files nor a drop-in that depends on it (it says `kept`). On a host that
still has the guard it stays whole while a unit requires it, and goes whole once none does.

## No runner group (ADR-056)

No special runner group is created: the runners stay in the organisation's `Default` group, which keeps serving public
repositories. What keeps a stranger's job off a runner is the approval of pull requests; what contains it is this installer, so
run it on every runner host.

## The env files under `/media/nvme/Dev` (S-02 follow-up): the owner decides and runs this

They belong to `gio`, so it needs no `sudo`. The unit already hides `/media` from the runner; this closes the files for every other
user and for a runner that is not hardened. List first, change second:

```bash
# 1. the files that are readable by others (a dry listing: nothing changes)
find /media/nvme/Dev \( -name node_modules -o -name .git \) -prune -o -type f \
  \( -name '.env' -o -name '.env.*' -o -name '.npmrc' -o -name '.yarnrc.yml' -o -name '*.pem' \) \
  ! -name '*.example' -perm /o+rwx -print

# 2. the same set, made private to the owner and the group
find /media/nvme/Dev \( -name node_modules -o -name .git \) -prune -o -type f \
  \( -name '.env' -o -name '.env.*' -o -name '.npmrc' -o -name '.yarnrc.yml' -o -name '*.pem' \) \
  ! -name '*.example' -perm /o+rwx -exec chmod o-rwx -- {} +
```

One command closes the whole tree for others instead: `chmod o-x /media/nvme/Dev` (nobody else can then walk into it). Check that no
service of another user reads from there first.

## A second host (app1)

The same command, with that host's own `--unit` and `--runner-user` if they differ. The backups are per host.

## Updating the runner

The runner updates itself by replacing its `bin/` and `externals/` folders. The drop-in makes those read-only (a job must not be able
to leave a changed runner behind), so a self-update **fails** while the drop-in is on, and GitHub stops giving jobs to a runner that
is too old. To update: `sudo ops/runner/install.sh install ... --writable-runner --no-restart`, `sudo systemctl restart <unit>`, wait
for the runner to update itself, then run the install again without `--writable-runner`.

## Updating semgrep

**One version everywhere** (owner, 2026-12-19): the latest release, **1.190.0** (PyPI, 2026-12-17). The semgrep this installer puts on
the host (`--semgrep-version`, default 1.190.0) and the `semgrep/semgrep` Docker image that a repository's wrapper pins by digest
(`semgrep/semgrep:1.190.0@sha256:7addb2e70ff1a67e571b3b5ace219c6148b3cb0ba533008a6e1cf5d6ef164402`) are always the same version, so that
a gate gives the same findings in a job, in a container and on a workstation. When one moves, the other moves in the same change.

The installer compares the version it is asked for with the one it recorded in `/home/runner/.local/bin/.qpanel-runner-tools`: a
different one is installed with `pipx install --force` (an upgrade, or a downgrade: the pin is exact), the same one is left alone. So a
host installed with an older default is brought up to date by running the installer again with its earlier options. To change **only**
semgrep, without running the whole installer, run this when no job is running (replacing the environment under a running gate would
fail it):

```bash
pgrep -u runner -f 'Runner\.Worker' || sudo runuser -u runner -- env -i HOME=/home/runner PATH=/usr/bin:/bin LANG=C.UTF-8 \
  PIPX_HOME=/home/runner/.local/pipx PIPX_BIN_DIR=/home/runner/.local/bin pipx install --force semgrep==1.190.0
sudo runuser -u runner -- /home/runner/.local/bin/semgrep --version     # 1.190.0
```

The record in `.qpanel-runner-tools` still names the older version after that; the next run of the installer installs 1.190.0 once more
and corrects it. `ops/runner/install.sh status` prints the version the host really answers.

## What it does not stop, and what to check on the machine

These are the places where the design is weaker than the first reading, or where nobody has run it yet. None of them is hidden by a
green self-test.

| What | Why it matters, what to do |
|---|---|
| A job can `nsenter` the rootless daemon's namespaces | The daemon runs as the same user, outside the unit, so `/proc/<its pid>` is visible to a job and its mount namespace shows the host's real mounts: `InaccessiblePaths=/media` does not hold against that. The real barrier for the env files is their file mode (the `chmod` above). `PrivatePIDs=yes` would hide the daemon's processes; it was not tried with `runsvc.sh` as PID 1 of a namespace |
| `docker run --network host` (the gates' CI Redis cluster, ports 12000-21999) | In rootless Docker the "host" network is the daemon's own namespace: a client on the host does not reach it. Expect the Redis cluster step to fail until it publishes its ports (`-p`) or the gates talk to it through `docker exec` |
| `PrivateTmp=yes` | A job's `/tmp` is not the daemon's: `docker run -v /tmp/x:/x` mounts the daemon's `/tmp`, not the job's. `$RUNNER_TEMP` is inside the work folder and is fine |
| `NoNewPrivileges` | A job that uses `sudo`, or any setuid program, stops working. None of the gates should |
| Caches persist between jobs | `~/.cache`, `~/.yarn`, `~/.npm`, the trivy database: a job can poison the next one's cache, as on any shared runner. Only the work folder is emptied |
| A job sees every process of the host and its command line | `ProtectProc=default`: hiding them broke `services:` containers. Never put a secret on a command line on a runner host |
| A job can read the runner's own credentials | It is the same user; hardening in place cannot change that. Ephemeral runners would |
| A job reaches the LAN and the host's services | No network guard (ADR-061): the login of each service (PostgreSQL role and `pg_hba.conf`, Redis ACL) is what stands between a job and its data. A container still cannot reach the host's `127.0.0.1` through `10.0.2.2`: the rootless daemon runs with `DISABLE_HOST_LOOPBACK` |
| `docker run -u "$(id -u):$(id -g)" -v "$PWD":/src …` on the work folder (a gate's `semgrep:ci` wrapper in the marketplace repositories) | With rootless Docker the runner's own uid is root inside the container and every other uid maps into the subuid range, which owns nothing in the work folder: the container user cannot write the bind mount (`Permission denied: 'semgrep.sarif'`, the `marketplace-*` gates since 2026-12-17). The rule for such a job: `-u 0:0` when the daemon is rootless (safe: container root is the runner user and no more), the host's uid and gid when it is rootful (a workstation, a runner that is not hardened). Tell them apart with `docker info --format '{{.SecurityOptions}}'`, which lists `name=rootless` for a rootless daemon. The fix belongs to the job (its wrapper), not to the installer: `-u 0:0` on a rootful daemon would leave root-owned files in the work folder |
| `semgrep` is installed with `pipx` | pip checks no hash: the PyPI TLS connection is the only integrity. Trivy is checksummed. The host's version and the Docker image's pin are one version, see "Updating semgrep" |
| The user manager must be up at boot | With linger it is. A job that starts in the first seconds, before the rootless daemon is up, fails at its first `docker` call |
| `ExecStartPre` group check | Refuses to start the runner while the user is in `docker`, `sudo`, `adm`, `disk`, `lxd`, `libvirt`, `wheel` or `root`. After `gpasswd -d` the running runner keeps its old groups until the restart |
| Disk | The rootless daemon stores its images under `/home/runner/.local/share/docker` |

## Tests

```bash
scripts/runner-selftest.sh          # also run by the pre-push hook and by gates.yml
ops/runner/prove-isolation.sh --selftest
```

The self-test installs into a `mktemp -d` tree with `--root`, checks every file it writes (each hardening key of the drop-in, the
group check run by a shell, no address filter, no secret), that a second run changes nothing, that `rollback` restores, and that a
foreign unit, a foreign file, a missing `--trivy-sha256` and a wrong checksum are refused. It builds a pretend host that still has the
guard and checks the order of its removal, that no unit is restarted for it and that no rollback brings it back. Every check has a
negative control.
