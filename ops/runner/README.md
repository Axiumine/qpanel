# Hardened CI runners

Makes the **existing** GitHub Actions runner of a host safe to run jobs of public repositories, in place
([ADR-051](../../docs/adr/ADR-051-public-repositories-run-only-on-hardened-runners.md), findings S-02, S-03 and S-10 of the fix
plan). A job of a public repository then cannot read the owner's other projects, cannot become root, and cannot reach the LAN or
the host's own services. One installer per runner host, run by the owner with `sudo`.

⚠️ **Written and tested without the real machine.** The self-test (`scripts/runner-selftest.sh`) proves the installer's files, the
guard's rules on a pretend network and the hook; nothing in it starts systemd, rootless Docker or the real runner. The first real
`install` is the test of those: do it with `--dry-run` first, read the output, and keep `rollback` at hand.

| File | What it does | Runs |
|---|---|---|
| `install.sh` | `install`, `rollback`, `status` | on the runner host, as root |
| `guard.sh` | the nft egress guard (table `inet qpanel_runner_guard`) | installed to `/usr/local/libexec/qpanel-runner/`, run by the guard unit |
| `job-completed.sh` | after each job: stops the leftovers, then empties the runner's work folder | installed there too, run by the runner |
| `stop-leftovers.sh` | stops what a job left running in the cgroup of the runner service | installed there too, run by the hook |
| `prove-isolation.sh` | the check of ADR-051 item 5, from inside a job | in a CI job; `--selftest` runs it against fakes |
| `systemd/` | the guard unit, the rootless Docker user unit, the drop-in template | copied or rendered by `install.sh` |

## What it does

1. **Rootless Docker** for the runner user: `loginctl enable-linger`, a user unit `qpanel-runner-docker.service` (in
   `/etc/systemd/user`, root's), `DOCKER_HOST` of the runner set to `/run/user/<uid>/docker.sock`. It checks that `docker info` says
   `rootless`, **then** `gpasswd -d runner docker`, then that `id runner` no longer lists the group.
2. **A drop-in** `/etc/systemd/system/<unit>.d/10-hardening.conf` (the vendor unit is not touched): no new privilege, no capability,
   `ProtectSystem=strict`, only `/home/runner` visible and writable (`/home` is an empty read-only tmpfs otherwise), a private
   `/tmp` and `/dev`, `/media /mnt /srv /var/backups /var/lib/docker /root` and the sockets that would let a job out inaccessible,
   the kernel's tunables, modules and logs protected, `RestrictAddressFamilies`, and the kernel's own IP filter
   (`IPAddressDeny`) as a second layer under the nft table. The runner's programs and credentials and the tools of the gates are
   read-only inside the home. `Requires=` the guard unit: **no guard table, no runner**, and an `ExecStartPre` refuses to start
   it while the user is in a group that is root on the host.
3. **An nft egress guard** keyed on the runner's uid (`meta skuid`, subuid range included), loaded by
   `qpanel-runner-guard.service`. It covers the job, its containers (their traffic leaves through slirp4netns, a process of the same
   user) and anything it forks. The policy is the next table. Only a packet that carries the runner's uid is sent to the rules
   (`meta skuid { … } jump runner_egress`); every other one, the kernel's own (neighbour discovery, echo replies, resets) included,
   is accepted by the chain's policy. The first version excluded the others (`meta skuid != { … } accept`), which never matches a
   packet without an owner: those met "multicast: drop" and "LAN: reject", and the host lost IPv6 neighbour discovery (2026-12-17).
4. **The tools the gates need, on the runner's PATH** (the Release runs fail at "Gate 1 - SAST" with exit 127 today): `semgrep`
   pinned (`pipx install semgrep==1.190.0`) and `trivy` pinned (0.76.2, from the official release, SHA-256 checked) in
   `/home/runner/.local/bin`, which the drop-in's `PATH` and the runner's `.path` file put first. The semgrep pin follows the owner's
   decision of 2026-12-19: the latest release (1.190.0) everywhere, see "Updating semgrep".
5. **The work folder is emptied after each job** by `job-completed.sh` (`ACTIONS_RUNNER_HOOK_JOB_COMPLETED`): the checkout, the
   downloaded actions and the tool cache, which a later job would otherwise run. It refuses to delete anything it cannot prove is the
   runner's own work folder. Before that it runs `stop-leftovers.sh`: a process that detached from the runner, or a tool that ignored
   the cancellation of its job, keeps its memory and leaves the next job in a service already at its limit, whose worker is then killed
   before it reads its job (seen on 2026-12-21, on a runner outside this repository). The script stops only the processes of the
   `actions.runner.*.service` cgroup it runs in, never the runner's own, and elsewhere it does nothing.

It never touches another runner: it refuses `--unit`/`--runner-user` that look like Aximem's, a unit that does not run
`runsvc.sh` as the runner user, and any file at its paths that does not carry the marker `qpanel-runner-managed`. Its nft table is
`qpanel_runner_guard`; `guard.sh` refuses any other name.

## The egress guard

| What a job tries | Answer |
|---|---|
| a public address | allowed |
| the resolvers of the host, port 53 | allowed |
| a `--lan-cidr` range, a private, link-local, shared or reserved range, a network the host is attached to (`ip route`) | refused: "No route to host" |
| the host's own addresses and loopback, on the ports of the services (PostgreSQL 5432, Redis 6379-6381 and 16379-16381, Aximem 8020 and 8091, Axiworker 8090, the four qPanel services 4141-4144, the web app 3141, Ollama 11434, and every `--host-service-port`) | refused |
| the host's own addresses, TCP, on the kernel's ephemeral range (32768-60999), where the runner's rootless Docker publishes a service container's random port | allowed |
| any other port of the host's own addresses, except those of `--allow-host-port` | refused |
| one TCP port of one address of `--allow-lan-endpoint` (ADR-054), nothing else of that address | allowed, though the address is in the LAN |
| broadcast, multicast | dropped |

The refusal says "No route to host", never "Connection refused", so that `prove-isolation.sh` can tell a guard from a service that is
merely not there. `guard.sh check` prints what is blocked.

## Before you run it

On the runner host: `nftables`, `pipx`, `curl`, `docker-ce-rootless-extras`, `uidmap`, `slirp4netns`, `dbus-user-session`, a
`/etc/subuid` and `/etc/subgid` line for the runner user (65536 ids), and user namespaces enabled. `install` checks all of it and
lists what is missing before it changes anything.

The runner must be configured (its `.runner` file is how the installer finds the work folder).

## Install

The LAN ranges are the owner's and never live in this repository: `--lan-cidr` is required, repeatable, IPv4 or IPv6. The trivy
checksum is required too: take it from the release's own file, and the installer refuses a wrong one.

```bash
# the checksum of the pinned trivy archive
gh release download v0.76.2 --repo aquasecurity/trivy --pattern 'trivy_0.76.2_checksums.txt' --output - | grep 'Linux-64bit.tar.gz'

# 1. what it would do; nothing changes
sudo ops/runner/install.sh install --lan-cidr <your LAN range> --trivy-sha256 <sha256> --dry-run

# 2. do it
sudo ops/runner/install.sh install --lan-cidr <your LAN range> --trivy-sha256 <sha256>
```

Options worth knowing (all in the header of `install.sh`):

| Option | Use |
|---|---|
| `--lan-cidr CIDR` | required, repeatable: a network of your LAN that is not already a private range |
| `--allow-host-port PORT` | repeatable, `A-B` too: a port of the host a job may reach. None by default. The CI Redis cluster (ports 12000-21999 of the gates) needs it if it runs on `--network host`, see "Check on the machine" |
| `--allow-lan-endpoint ADDR:PORT` | repeatable, `[ADDR]:PORT` for IPv6: one TCP port of one LAN address a job may reach, nothing else of that address. None by default. See "A LAN endpoint for another repository's CI" |
| `--host-service-port PORT` | repeatable: one more service of the host that no job may reach |
| `--hide-path PATH` | repeatable: another folder the runner must not see (`/var/lib/qpanel` on a deploy host) |
| `--unit`, `--runner-user` | default: the one `actions.runner.<org>.<name>.service` the host has (more than one is refused: pass the name), and `runner` |
| `--dns IP` | repeatable: default the nameservers of `/etc/resolv.conf` and of systemd-resolved |
| `--no-restart` | write everything, restart the runner later yourself |
| `--writable-runner` | see "Updating the runner" |
| `--skip-tools` | do not install semgrep and trivy |

The runner is restarted at the end, unless a job is running (then it says so and leaves the restart to you). A running job is
never killed by the installer.

Run it again after any change of option: it is idempotent, rewrites only what changed and backs up what it replaces, and loads the
new settings into the nft table at once (`guard.sh up`: one transaction, no unit restarted). Give it every option of the earlier run
again: the settings are rewritten from the flags, and one that is missing is taken out.

## A LAN endpoint for another repository's CI

**Who asked:** the CLA repository's CI (label `cla-ci`, which the owner moved to the organisation runner on 2026-12-15). **Who
decided:** the owner, 2026-12-15 (ADR-054). Its tests use the owner's PostgreSQL server on the LAN, and connect to `127.0.0.1:1` as
"nothing listens", expecting "Connection refused". Its jobs use the runner's rootless Docker like every other job: nothing about
Docker changes here.

**What it opens, and nothing more:**

| Flag | Setting of `guard.conf` | What a job gets |
|---|---|---|
| `--allow-lan-endpoint ADDR:PORT` | `ALLOW_LAN_ENDPOINTS` | TCP to that port of that address: an nft `accept` after the refusals of the host and of multicast and before the refusal of the LAN, and `IPAddressAllow=ADDR` in the drop-in |
| `--allow-host-port 1` | `ALLOW_HOST_PORTS` | loopback port 1 answers "Connection refused" (nothing listens there) instead of "No route to host" |

**Why it is narrow:**

- One address and one TCP port per endpoint: never a range, never a network. Another port of the same address, any other LAN host and
  the same port of another host are still refused with "No route to host".
- An address of the host itself, loopback, `0.0.0.0` and a multicast address are refused when the settings are read: a service of the
  host is `--allow-host-port`'s, and its list of services (PostgreSQL, Redis, ...) still wins over an endpoint.
- systemd's `IPAddressAllow=` knows addresses, not ports, and the containers' traffic leaves outside the unit. The table is therefore
  what keeps the endpoint to its one port, and the only layer that covers the containers; the drop-in only stops denying the address.
  Both lists come from the same setting (`guard.sh allow-addrs`), so they cannot drift apart.
- The address is the owner's: it lives in `/etc/qpanel-runner/guard.conf` and in the drop-in, given on the command line, and never in
  this repository (the tests use `192.0.2.0/24` and `2001:db8::/32`).

**What it does not do:** the allowance belongs to the runner's user, not to a repository. Every job that runs on this runner can open
a connection to that port. PostgreSQL's own login (role, `pg_hba.conf`) is what stands between such a job and the data: give CLA's
role only what its tests need.

**Apply it** (repeat the options of the earlier run, here only `--lan-cidr`):

```bash
sudo ops/runner/install.sh install --lan-cidr <your LAN range> --allow-host-port 1 --allow-lan-endpoint <postgres address>:5432 --dry-run
sudo ops/runner/install.sh install --lan-cidr <your LAN range> --allow-host-port 1 --allow-lan-endpoint <postgres address>:5432 --no-restart
```
With Patroni (or any cluster whose primary can move) give **one `--allow-lan-endpoint` per node**: the primary of tomorrow is another
address, and a single one would stop the tests at the next failover. The client lists every node in its connection string and asks
for the writable one (`target_session_attrs=read-write`).

The table has the new rule when the second command ends. The drop-in is read at the `daemon-reload` it runs. If the runner has not
been restarted since the first install, **the restart is the moment the whole drop-in becomes effective**: from then on a job gets only
the rootless Docker, `/media` and the other projects are hidden, and the file system is read-only. Restart when the runner is idle:

```bash
pgrep -u runner -f 'Runner\.Worker' || sudo systemctl restart actions.runner.<org>.<name>.service
```

**Check it:**

```bash
sudo /usr/local/libexec/qpanel-runner/guard.sh check                       # "open, LAN endpoints: <address>:5432 ..."
sudo nft list chain inet qpanel_runner_guard runner_egress | grep 'LAN endpoint'   # one rule per endpoint, each with one tcp dport
ops/runner/prove-isolation.sh --lan-host <a LAN host> --allow-lan-endpoint <postgres address>:5432   # from a job: the endpoint is open
                                                                          # and the same address on 22 and 65000 is refused
```

**Take it away:** the installer again without the flag (the setting is rewritten empty and the table reloaded).

## What changes on the machine

| Where | What | Undone by `rollback` |
|---|---|---|
| `/usr/local/libexec/qpanel-runner/` | `guard.sh`, `job-completed.sh`, `stop-leftovers.sh` (root's, the runner cannot edit them) | removed |
| `/etc/qpanel-runner/guard.conf` | the guard's settings: your LAN ranges, the resolvers, the ports, the LAN endpoints | removed |
| `/etc/systemd/system/qpanel-runner-guard.service` | loads the nft table, enabled | disabled, removed |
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
sudo systemctl status actions.runner.Axiumine.example-runner.service qpanel-runner-guard.service
sudo /usr/local/libexec/qpanel-runner/guard.sh check            # what is blocked
sudo nft list table inet qpanel_runner_guard                    # the rules, with counters
id runner                                                       # no docker group
sudo systemctl show actions.runner.Axiumine.example-runner.service -p ProtectSystem -p NoNewPrivileges -p InaccessiblePaths
```

Then the proof from inside a job, which is the only one that sees what a job sees. Wire it into a workflow of the root repository
(it takes the LAN samples from repository variables, because they must not be written in a public file):

```yaml
  isolation:
    runs-on: [self-hosted, Linux, X64]
    steps:
      - uses: actions/checkout@<the pinned SHA the other workflows use>
      - name: A job cannot reach the LAN, the host's services or other projects
        env:
          LAN_HOSTS: ${{ vars.RUNNER_PROOF_LAN_HOSTS }} # e.g. "<host in range 1> <host in range 2>"
        run: |
          args=()
          for host in $LAN_HOSTS; do args+=(--lan-host "$host"); done
          ops/runner/prove-isolation.sh "${args[@]}"
```

It prints PASS or FAIL for every check and exits non-zero on one FAIL.

## Roll back

```bash
sudo ops/runner/install.sh rollback --dry-run     # what it would undo
sudo ops/runner/install.sh rollback               # the last install
sudo ops/runner/install.sh rollback --all         # every install in the manifest
```

It puts the docker group back, disables the guard, removes the drop-in, the units and the hooks, restores `.path` and restarts the
runner. Semgrep, trivy and the rootless daemon's data stay. If the runner does not start after an install,
`journalctl -u actions.runner.Axiumine.example-runner.service -n 50` names the line, and `rollback` is the way back.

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

The same command with that host's own `--lan-cidr`, and its own `--unit` and `--runner-user` if they differ. The settings and the
backups are per host.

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
| `docker run --network host` (the gates' CI Redis cluster, ports 12000-21999) | In rootless Docker the "host" network is the daemon's own namespace: a client on the host does not reach it. Expect the Redis cluster step to fail until it publishes its ports (`-p`) or the gates talk to it through `docker exec`. `--allow-host-port 12000-21999` is then needed |
| `PrivateTmp=yes` | A job's `/tmp` is not the daemon's: `docker run -v /tmp/x:/x` mounts the daemon's `/tmp`, not the job's. `$RUNNER_TEMP` is inside the work folder and is fine |
| `NoNewPrivileges` | A job that uses `sudo`, or any setuid program, stops working. None of the gates should |
| Caches persist between jobs | `~/.cache`, `~/.yarn`, `~/.npm`, the trivy database: a job can poison the next one's cache, as on any shared runner. Only the work folder is emptied |
| A job sees every process of the host and its command line | `ProtectProc=default`: hiding them broke `services:` containers. Never put a secret on a command line on a runner host |
| A job can read the runner's own credentials | It is the same user; hardening in place cannot change that. Ephemeral runners would |
| `nft flush ruleset` | Removes the guard until `qpanel-runner-guard.service` is restarted (a restart of `nftables.service` re-loads it, `PartOf=`) |
| IPv6 and the ranges of a `--lan-cidr` of yours | The guard blocks the IPv6 ranges it names and the networks `ip route` shows; the public IPv6 address of your own LAN prefix must be given as `--lan-cidr` |
| `docker run -u "$(id -u):$(id -g)" -v "$PWD":/src …` on the work folder (a gate's `semgrep:ci` wrapper in the marketplace repositories) | With rootless Docker the runner's own uid is root inside the container and every other uid maps into the subuid range, which owns nothing in the work folder: the container user cannot write the bind mount (`Permission denied: 'semgrep.sarif'`, the `marketplace-*` gates since 2026-12-17). The rule for such a job: `-u 0:0` when the daemon is rootless (safe: container root is the runner user and no more), the host's uid and gid when it is rootful (a workstation, a runner that is not hardened). Tell them apart with `docker info --format '{{.SecurityOptions}}'`, which lists `name=rootless` for a rootless daemon. The fix belongs to the job (its wrapper), not to the installer: `-u 0:0` on a rootful daemon would leave root-owned files in the work folder |
| `semgrep` is installed with `pipx` | pip checks no hash: the PyPI TLS connection is the only integrity. Trivy is checksummed. The host's version and the Docker image's pin are one version, see "Updating semgrep" |
| The user manager must be up at boot | With linger it is. A job that starts in the first seconds, before the rootless daemon is up, fails at its first `docker` call |
| `ExecStartPre=+guard.sh preflight` | Refuses to start the runner while the user is in `docker`, `sudo`, `adm`, `disk`, `lxd`, `libvirt`, `wheel` or `root`. After `gpasswd -d` the running runner keeps its old groups until the restart |
| Disk | The rootless daemon stores its images under `/home/runner/.local/share/docker` |

## Tests

```bash
scripts/runner-selftest.sh          # also run by the pre-push hook and by gates.yml
ops/runner/prove-isolation.sh --selftest
```

The self-test installs into a `mktemp -d` tree with `--root`, checks every file it writes (each hardening key of the drop-in, the
settings, no address that was not given, no secret), that a second run changes nothing, that `rollback` restores, and that a foreign
unit, a foreign file, a missing `--lan-cidr` or `--trivy-sha256`, a bad `--allow-lan-endpoint` and a wrong checksum are refused. It
loads the guard's real rules into a throw-away network namespace and tries a pretend LAN, pretend host services and a pretend
Internet as the runner's uid (blocked), its subuid range (blocked) and another uid (untouched), and then a named LAN endpoint (open,
and nothing else of it, over IPv4 and IPv6) and `--allow-host-port 1`. Every check has a negative control. It needs `unshare` with a
subuid range, `nft`, `ip`, `setpriv` and `/usr/bin/python3` for the network part, and says so when it skips it.
