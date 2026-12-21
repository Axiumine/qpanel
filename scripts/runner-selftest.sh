#!/usr/bin/env bash
# runner-selftest.sh — ops/runner (install.sh, job-completed.sh, stop-leftovers.sh, prove-isolation.sh) against a pretend host
# (ADR-051, ADR-061). Nothing here touches the real host: the installer runs in its `--root` test mode on a `mktemp -d` tree with
# a fake runner folder. No sudo, no systemd, no nftables, no Docker, no token of anyone: the "runner token" of the fixture is a
# made-up sentinel that no output and no written file may ever hold.
#
# Every check has a negative control: the check function is run on a file with one expectation broken, and must fail.
# shellcheck disable=SC2329 # the functions below are run by `check` and `refute`, which take their name as an argument
set -uo pipefail

# shellcheck disable=SC2100 # a name, not arithmetic
TEST_NAME=runner-selftest
# shellcheck source=ops-test-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/ops-test-lib.sh"

RUNNER_OPS="$OPS_REAL/runner"
INSTALL_PATH_UNDER_TEST="runner/install.sh"
HOOK="$RUNNER_OPS/job-completed.sh"
PROVE="$RUNNER_OPS/prove-isolation.sh"

LAN4=192.0.2.0/24
ENDPOINT4=192.0.2.60
TOKEN_SENTINEL='throwaway-RUNNER-TOKEN-5d2f90'
TRIVY_VERSION=0.76.2
SEMGREP_VERSION=1.190.0 # the installer's default (owner, 2026-12-19: the latest semgrep everywhere)
SEMGREP_OLDER=1.187.0 # the default before it, as a host that was installed earlier still has it
RUNNER_UNIT=actions.runner.Axiumine.example-runner.service

# ---- the fixture: a pretend host -----------------------------------------------------------------------------------------------------
# new_host: $FIX, $ROOT_DIR and INSTALL_ARGS. A runner user `runner` (the installer's test mode reads no real account), its
# systemd unit as the real host has it, a runner folder with the files of a configured runner.
new_host() {
	FIX="$(TMPDIR="$BASE_TMPDIR" mktemp -d)"
	FIX="$(cd "$FIX" && pwd -P)"
	FIXTURES+=("$FIX")
	ROOT_DIR="$FIX/root"
	local runner="$ROOT_DIR/home/runner/actions-runner"
	mkdir -p "$ROOT_DIR/etc/systemd/system" "$runner/bin" "$runner/_work" "$FIX/bin" "$FIX/log"
	cat > "$ROOT_DIR/etc/systemd/system/$RUNNER_UNIT" << 'UNIT'
# /etc/systemd/system/actions.runner.Axiumine.example-runner.service
[Unit]
Description=GitHub Actions Runner (Axiumine.example-runner)
After=network-online.target

[Service]
ExecStart=/home/runner/actions-runner/runsvc.sh
User=runner
WorkingDirectory=/home/runner/actions-runner
KillMode=process
KillSignal=SIGTERM
TimeoutStopSec=5min

[Install]
WantedBy=multi-user.target
UNIT
	# The runner's own files. `.runner` and `.credentials` carry a sentinel: nothing may print or copy them.
	printf '{\n  "agentId": 7,\n  "agentName": "ci",\n  "workFolder": "_work",\n  "poolName": "%s"\n}\n' "$TOKEN_SENTINEL" > "$runner/.runner"
	printf '{"data":{"clientId":"%s"}}\n' "$TOKEN_SENTINEL" > "$runner/.credentials"
	printf '/usr/local/bin:/usr/bin:/bin\n' > "$runner/.path"
	: > "$runner/runsvc.sh"
	# A pretend trivy release: an archive with a script named trivy.
	mkdir -p "$FIX/trivy-src"
	printf '#!/bin/sh\necho "Version: %s"\n' "$TRIVY_VERSION" > "$FIX/trivy-src/trivy"
	tar -czf "$FIX/trivy.tar.gz" -C "$FIX/trivy-src" trivy
	TRIVY_SHA="$(sha256sum "$FIX/trivy.tar.gz" | cut -d' ' -f1)"
	INSTALL_ARGS=(--root "$ROOT_DIR" --trivy-sha256 "$TRIVY_SHA" --trivy-tarball "$FIX/trivy.tar.gz")
}

# inst <install.sh arguments…>: the installer in its test mode, output in $FIX/out, status in $RC.
inst() {
	run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" "$@"
}

# A listing of every file of a tree with its mode and its checksum, to tell "nothing changed" from "something did".
# snapshot DIR [live]: with "live" the backups under var/backups are left out (they only ever grow).
snapshot() {
	local skip='./nothing/*'
	[ "${2:-}" != live ] || skip='./var/backups*'
	(
		cd "$1" || exit 1
		find . -type f -not -path "$skip" -printf '%p %m\n' | sort
		find . -type f -not -path "$skip" -exec sha256sum {} + | sort
		find . -type d -not -path "$skip" | sort
	)
}

unit_path() { printf '%s/etc/systemd/system/%s' "$ROOT_DIR" "$1"; }

# ---- what the installed files must say ---------------------------------------------------------------------------------------------------
# The keys with one value, as patterns; the lists (one line, many items) are checked item by item from the arrays below, so that a
# negative control can take one item out.
DROPIN_PATTERNS=(
	'^SupplementaryGroups=$'
	'^NoNewPrivileges=yes$'
	'^CapabilityBoundingSet=$'
	'^ProtectSystem=strict$'
	'^TemporaryFileSystem=/home:ro$'
	'^BindPaths=/home/runner$'
	'^ReadWritePaths=/home/runner$'
	'^PrivateTmp=yes$'
	'^PrivateDevices=yes$'
	'^ProtectProc=default$'
	'^ProtectKernelTunables=yes$'
	'^ProtectKernelModules=yes$'
	'^ProtectKernelLogs=yes$'
	'^ProtectControlGroups=yes$'
	'^RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK$'
	'^RestrictSUIDSGID=yes$'
	'^Wants=user@1003\.service$'
	'^ExecStartPre=\+/bin/sh -c '"'"'! id -nG runner \| grep -qwE "docker\|sudo\|wheel\|root\|adm\|disk\|lxd\|libvirt"'"'"'$'
	'^Environment=PATH=/home/runner/\.local/bin:/usr/local/sbin'
	'^Environment=DOCKER_HOST=unix:///run/user/1003/docker\.sock$'
	'^Environment=ACTIONS_RUNNER_HOOK_JOB_COMPLETED=/usr/local/libexec/qpanel-runner/job-completed\.sh$'
	'^Environment=QPANEL_RUNNER_DIR=/home/runner/actions-runner$'
	'^Environment=QPANEL_RUNNER_WORK=/home/runner/actions-runner/_work$'
)
# Key, then the items that must be in its list.
READ_ONLY_ITEMS=(-/home/runner/.local/bin -/home/runner/.local/pipx -/home/runner/actions-runner/bin -/home/runner/actions-runner/externals
	-/home/runner/actions-runner/.credentials -/home/runner/actions-runner/.path -/home/runner/actions-runner/.runner)
INACCESSIBLE_ITEMS=(-/media -/mnt -/srv -/var/backups -/var/lib/docker -/root -/run/docker.sock -/run/user/1003/bus -/run/user/1003/systemd)
LIST_KEYS=(ReadOnlyPaths InaccessiblePaths)

list_items() {
	case "$1" in
	ReadOnlyPaths) printf '%s\n' "${READ_ONLY_ITEMS[@]}" ;;
	InaccessiblePaths) printf '%s\n' "${INACCESSIBLE_ITEMS[@]}" ;;
	*) return 1 ;;
	esac
}

# without_item FILE KEY ITEM: a copy of the file with one item taken out of one list.
without_item() {
	local file="$1" key="$2" item="$3" line word
	local -a words kept
	while IFS= read -r line; do
		if [[ "$line" == "$key="* ]]; then
			# shellcheck disable=SC2206 # the items of a unit's list are separated by blanks
			words=(${line#"$key="})
			kept=()
			for word in "${words[@]}"; do [ "$word" = "$item" ] || kept+=("$word"); done
			printf '%s=%s\n' "$key" "${kept[*]}"
		else
			printf '%s\n' "$line"
		fi
	done < "$file"
}

# Runs a check without its explanation on stderr: the explanation of a negative control is the point, not news.
quiet() { "$@" 2> /dev/null; }

# no_guard_lines FILE: nothing of the removed network guard, and no address filter of the unit (ADR-061).
no_guard_lines() {
	! grep -qE '^IPAddress|^(Requires|After)=.*qpanel-runner-guard|guard\.sh' "$1"
}

# drop_in_ok FILE: every hardening key of the drop-in is there, nothing is left of the template, and nothing filters the network.
drop_in_ok() {
	local file="$1" pattern key item
	[ -s "$file" ] || return 1
	for pattern in "${DROPIN_PATTERNS[@]}"; do
		grep -qE -- "$pattern" "$file" || { echo "    drop-in lacks: $pattern" >&2; return 1; }
	done
	for key in "${LIST_KEYS[@]}"; do
		while read -r item; do
			grep -E "^$key=" "$file" | sed 's/^[^=]*=//' | tr ' ' '\n' | grep -qxF -- "$item" ||
				{ echo "    drop-in lacks $item in $key" >&2; return 1; }
		done < <(list_items "$key")
	done
	! grep -qE '@[A-Z_]+@' "$file" && no_guard_lines "$file"
}

sentinel_in_output() { grep -qF -- "$TOKEN_SENTINEL" "$FIX/out"; }

# No file the installer reads or writes holds the token sentinel of the fixture, outside the two fixture files that own it.
no_sentinel_written() {
	local hits
	hits="$(grep -rlF -- "$TOKEN_SENTINEL" "$ROOT_DIR" 2> /dev/null | grep -v -e '/actions-runner/\.runner$' -e '/actions-runner/\.credentials$' || true)"
	[ -z "$hits" ]
}

# ---- 1. lint: the scripts, the marker, the tabs, no real address --------------------------------------------------------------------------
echo "$TEST_NAME: the files"

SOURCES=("$RUNNER_OPS/install.sh" "$HOOK" "$PROVE")
for f in "${SOURCES[@]}" "$RUNNER_OPS/systemd/qpanel-runner-docker.service" "$RUNNER_OPS/systemd/10-hardening.conf.in"; do
	check "$(basename "$f") exists and carries the marker the installer looks for" grep -q 'qpanel-runner-managed' "$f"
done
for f in "${SOURCES[@]}"; do
	check "$(basename "$f") parses (bash -n)" bash -n "$f"
	check "$(basename "$f") is executable" test -x "$f"
	refute "$(basename "$f") has no space-indented line (shell is tab-indented)" grep -qE '^ +[^ #]' "$f"
done
if command -v shellcheck > /dev/null 2>&1; then
	for f in "${SOURCES[@]}"; do check "$(basename "$f") passes shellcheck" shellcheck -x "$f"; done
else
	skip 'shellcheck is not installed'
fi

# No address of the owner's network: only the documentation ranges, loopback and the two private literals the files use.
scan_addresses() {
	local file="$1" token
	while read -r token; do
		case "$token" in
		192.0.2.* | 198.51.100.* | 203.0.113.* | 10.0.0.0/8 | 127.0.0.* | 10.0.2.2) ;;
		*) echo "    $file: $token" >&2; return 1 ;;
		esac
	done < <(grep -oE '[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}(/[0-9]+)?' "$file" | sort -u)
	! grep -nE '(^|[^0-9a-fA-F:])[23][0-9a-f]{3}:[0-9a-f:]+' "$file" | grep -v '2001:db8' | grep -q .
	! grep -niE '\.[l]an\b|gio\.[l]an' "$file"
}
tree_clean() {
	local file
	for file in "$RUNNER_OPS"/* "$RUNNER_OPS"/systemd/* "$REPO/scripts/runner-selftest.sh"; do
		[ -f "$file" ] || continue
		scan_addresses "$file" || return 1
	done
}
check 'no address of a real network, no LAN host name, in ops/runner or in this test' tree_clean
printf 'x 10.%s.30.40 y\n' 20 > "$BASE_TMPDIR/.runner-selftest-addr.$$"
refute 'negative control: a stray LAN address is found' quiet scan_addresses "$BASE_TMPDIR/.runner-selftest-addr.$$"
rm -f -- "$BASE_TMPDIR/.runner-selftest-addr.$$"

# ---- 2. refusals: nothing is written ---------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: refusals"
new_host
before="$(snapshot "$ROOT_DIR")"

run "$INSTALL_PATH_UNDER_TEST" install --root "$ROOT_DIR" --trivy-tarball "$FIX/trivy.tar.gz"
check 'trivy without --trivy-sha256 is refused (status 2)' equals "$RC" 2
check 'and the message says where to read the checksum' output_has 'trivy_0.76.2_checksums.txt'
refute 'and no archive was unpacked' test -e "$ROOT_DIR/home/runner/.local/bin/trivy"

run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --unit actions.runner.Axiumine.aximem-ci-runner.service
check 'the unit of the Aximem runner is refused (status 2)' equals "$RC" 2
check 'and the message says it has its own guard' output_has 'Aximem runner'
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --unit aximem-ci-runner.service
check 'a unit that is not a GitHub runner service is refused' equals "$RC" 2
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --unit 'actions.runner.x;y.service'
check 'a unit name with a shell character is refused' equals "$RC" 2
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --runner-user aximem-ci
check 'the user of the Aximem runner is refused' equals "$RC" 2
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --runner-user root
check 'root is refused' equals "$RC" 2
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --hide-path '/srv/../etc'
check 'a --hide-path with .. is refused' equals "$RC" 2
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --trivy-sha256 nothex
check 'a malformed checksum is refused' equals "$RC" 2

# A unit that runs as somebody else is not this installer's to harden.
sed 's/^User=runner$/User=somebody/' "$(unit_path "$RUNNER_UNIT")" > "$(unit_path actions.runner.Axiumine.other.service)"
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}" --unit actions.runner.Axiumine.other.service
check 'a unit that runs as another user is refused' equals "$RC" 2
rm -f -- "$(unit_path actions.runner.Axiumine.other.service)"

# With no --unit it hardens the one runner unit the host has, and asks when it has two or none; the Aximem runner's is never a candidate.
sed 's/^User=runner$/User=runner/' "$(unit_path "$RUNNER_UNIT")" > "$(unit_path actions.runner.Axiumine.second-runner.service)"
run "$INSTALL_PATH_UNDER_TEST" status --root "$ROOT_DIR"
check 'two runner units and no --unit is refused (status 2)' equals "$RC" 2
check 'and the refusal says to pass --unit' output_has '--unit is needed'
rm -f -- "$(unit_path actions.runner.Axiumine.second-runner.service)"
printf '[Service]\nUser=aximem-ci\n' > "$(unit_path actions.runner.Axiumine.aximem-ci.service)"
run "$INSTALL_PATH_UNDER_TEST" status --root "$ROOT_DIR"
check 'the Aximem runner unit is no candidate: the one other unit is found' equals "$RC" 0
check 'and it is the qPanel runner unit' output_has "unit:        $RUNNER_UNIT"
rm -f -- "$(unit_path actions.runner.Axiumine.aximem-ci.service)"
mv -- "$(unit_path "$RUNNER_UNIT")" "$FIX/unit.moved"
run "$INSTALL_PATH_UNDER_TEST" status --root "$ROOT_DIR"
check 'no runner unit and no --unit is refused (status 2)' equals "$RC" 2
mv -- "$FIX/unit.moved" "$(unit_path "$RUNNER_UNIT")"

# A file at one of its paths that is not its own is never replaced.
mkdir -p "$(unit_path "$RUNNER_UNIT.d")"
printf '[Service]\nNice=3\n' > "$(unit_path "$RUNNER_UNIT.d")/10-hardening.conf"
run "$INSTALL_PATH_UNDER_TEST" install "${INSTALL_ARGS[@]}"
check 'a foreign 10-hardening.conf is refused (status 2)' equals "$RC" 2
check 'and left as it was' grep -q '^Nice=3' "$(unit_path "$RUNNER_UNIT.d")/10-hardening.conf"
rm -rf -- "${ROOT_DIR:?}/etc/systemd/system/$RUNNER_UNIT.d"
check 'after all the refusals the tree is as it was' equals "$(snapshot "$ROOT_DIR")" "$before"

# ---- 3. a dry run changes nothing ----------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: dry run"
new_host
before="$(snapshot "$ROOT_DIR")"
inst --dry-run
check 'a dry run succeeds' equals "$RC" 0
check 'and says it would write the drop-in' output_has 'would write /etc/systemd/system/actions.runner.Axiumine.example-runner.service.d/10-hardening.conf'
check 'and says it would run the system commands' output_has 'would run: systemctl daemon-reload'
refute 'and says nothing of a guard on a host that never had one' output_has 'guard'
check 'and the rootless step' output_has 'would run: gpasswd -d runner docker'
check 'and the tree is exactly as it was' equals "$(snapshot "$ROOT_DIR")" "$before"
refute 'and no manifest or backup was made' test -e "$ROOT_DIR/var/backups"

# ---- 4. the install, and what it writes --------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: install"
new_host
cp -p "$ROOT_DIR/home/runner/actions-runner/.path" "$FIX/path.original"
cp -p "$(unit_path "$RUNNER_UNIT")" "$FIX/unit.original"
before="$(snapshot "$ROOT_DIR")"
inst
check 'the install succeeds' equals "$RC" 0
for f in job-completed.sh stop-leftovers.sh; do
	check "$f is installed, root's and executable" test -x "$ROOT_DIR/usr/local/libexec/qpanel-runner/$f"
	check "$f is a copy of the source" cmp -s "$RUNNER_OPS/$f" "$ROOT_DIR/usr/local/libexec/qpanel-runner/$f"
done
DROPIN="$ROOT_DIR/etc/systemd/system/$RUNNER_UNIT.d/10-hardening.conf"
check 'the drop-in has every hardening key, concrete values and no template left' drop_in_ok "$DROPIN"
check 'the vendor unit is not touched' cmp -s "$FIX/unit.original" "$(unit_path "$RUNNER_UNIT")"
check 'the user unit for rootless Docker is installed as it is' cmp -s "$RUNNER_OPS/systemd/qpanel-runner-docker.service" \
	"$ROOT_DIR/etc/systemd/user/qpanel-runner-docker.service"
refute 'no guard unit is written' test -e "$(unit_path qpanel-runner-guard.service)"
refute 'no guard script or settings either' test -e "$ROOT_DIR/usr/local/libexec/qpanel-runner/guard.sh" -o -e "$ROOT_DIR/etc/qpanel-runner"
refute 'no address filter is set on the running unit' output_has 'systemctl set-property'
check 'a fresh install restarts the runner' output_has "would run: systemctl restart $RUNNER_UNIT"
check 'the drop-in is mode 644' equals "$(stat -c '%a' "$DROPIN")" 644
check 'the PATH file of the runner starts with its tool folder' equals "$(cat "$ROOT_DIR/home/runner/actions-runner/.path")" \
	'/home/runner/.local/bin:/usr/local/bin:/usr/bin:/bin'
check 'trivy is installed from the archive whose checksum was given' test -x "$ROOT_DIR/home/runner/.local/bin/trivy"
check 'and the tool state says which versions' grep -qx "trivy $TRIVY_VERSION" "$ROOT_DIR/home/runner/.local/bin/.qpanel-runner-tools"
check 'semgrep is pinned (pipx would run)' output_has "pipx install semgrep==$SEMGREP_VERSION"
check 'the work folder named by .runner is the one the hook gets' grep -qx 'Environment=QPANEL_RUNNER_WORK=/home/runner/actions-runner/_work' "$DROPIN"
check 'the manifest has the run' grep -q '^run ' "$ROOT_DIR/var/backups/qpanel-runner/manifest"
check 'the original PATH file was backed up' grep -q '^replaced /home/runner/actions-runner/\.path ' "$ROOT_DIR/var/backups/qpanel-runner/manifest"
refute 'the token sentinel is in no output' sentinel_in_output
check 'and in no file the installer wrote or backed up' no_sentinel_written
check 'the runner'"'"'s own files are untouched but .path' equals "$(cat "$ROOT_DIR/home/runner/actions-runner/.credentials")" "{\"data\":{\"clientId\":\"$TOKEN_SENTINEL\"}}"

# Negative controls: the checks above fail when one expectation is broken.
for pattern in "${DROPIN_PATTERNS[@]}"; do
	grep -vE -- "$pattern" "$DROPIN" > "$FIX/broken.conf"
	refute "negative control: a drop-in without /$pattern/ fails the check" quiet drop_in_ok "$FIX/broken.conf"
done
for key in "${LIST_KEYS[@]}"; do
	while read -r item; do
		without_item "$DROPIN" "$key" "$item" > "$FIX/broken.conf"
		refute "negative control: $key without $item fails the check" quiet drop_in_ok "$FIX/broken.conf"
	done < <(list_items "$key")
done
for line in 'IPAddressAllow=localhost' 'IPAddressDeny=192.0.2.0/24' 'Requires=qpanel-runner-guard.service' 'After=qpanel-runner-guard.service' \
	'ExecStartPre=+/usr/local/libexec/qpanel-runner/guard.sh preflight'; do
	{ cat "$DROPIN"; echo "$line"; } > "$FIX/broken.conf"
	refute "negative control: a drop-in with '$line' fails the check" quiet drop_in_ok "$FIX/broken.conf"
done
{ cat "$DROPIN"; echo 'Environment=X=@UNIT@'; } > "$FIX/broken.conf"
refute 'negative control: a template placeholder left in the drop-in fails the check' quiet drop_in_ok "$FIX/broken.conf"
mkdir -p "$FIX/leak/home/runner"
printf '%s\n' "$TOKEN_SENTINEL" > "$FIX/leak/home/runner/copy"
leak_check() { ROOT_DIR="$FIX/leak" no_sentinel_written; }
refute 'negative control: a copied token is found by the sentinel check' leak_check
cp "$FIX/out" "$FIX/out.install"
printf 'x %s\n' "$TOKEN_SENTINEL" > "$FIX/out"
check 'negative control: a token in the output is found' sentinel_in_output
cp "$FIX/out.install" "$FIX/out"

# The group check of the drop-in, run by a shell as systemd runs it, against a pretend `id`: the runner starts only while its
# user is in no group that is root on the host.
cat > "$FIX/bin/id" << 'ID'
#!/bin/sh
cat "$FIX_GROUPS"
ID
chmod 755 "$FIX/bin/id"
GROUP_CHECK="$(sed -n "s|^ExecStartPre=+/bin/sh -c '\(.*\)'$|\1|p" "$DROPIN")"
# starts_with GROUPS: the check lets a runner in those groups start.
starts_with() {
	printf '%s\n' "$1" > "$FIX/groups"
	[ -n "$GROUP_CHECK" ] && FIX_GROUPS="$FIX/groups" PATH="$FIX/bin:$PATH" /bin/sh -c "$GROUP_CHECK"
}
check 'the runner starts with no privileged group' starts_with 'runner'
check 'and with groups whose names only hold one inside a word' starts_with 'runner lpadmin systemd-journal'
for group in docker sudo wheel root adm disk lxd libvirt; do
	refute "the runner does not start while its user is in the group $group" starts_with "runner $group"
done

# systemd's own parser accepts every key of the drop-in and of the units. It knows nothing of the host, so a program that is not
# there and a user that does not exist are expected; an unknown key, a bad value or a misplaced section are not.
analyze_units() {
	local dir="$FIX/analyze" unit="$RUNNER_UNIT" extra="${1:-}"
	rm -rf -- "${dir:?}"
	mkdir -p "$dir/$unit.d"
	cp "$(unit_path "$unit")" "$dir/"
	cp "$DROPIN" "$dir/$unit.d/"
	[ -z "$extra" ] || printf '%s\n' "$extra" >> "$dir/$unit.d/10-hardening.conf"
	cp "$ROOT_DIR/etc/systemd/user/qpanel-runner-docker.service" "$dir/"
	{
		(cd "$dir" && LC_ALL=C systemd-analyze verify --man=no "$dir/$unit" 2>&1)
		# The user manager needs a runtime directory. A CI job has no login session, so it gets a private one of its own.
		(cd "$dir" && mkdir -m 700 run && XDG_RUNTIME_DIR="$dir/run" LC_ALL=C systemd-analyze --user verify --man=no "$dir/qpanel-runner-docker.service" 2>&1)
	} | drop_host_noise || true
}
# What systemd-analyze says about the units of the machine it runs on (a CI host has its own, and their keys age with its systemd),
# a warning about a file of ours has our directory in front of it and stays.
drop_host_noise() {
	grep -v -e 'is not executable' -e 'No such file' -e 'Permission denied' -e '^/usr/lib/systemd/' -e '^/lib/systemd/' -e '^/etc/systemd/'
}
# Says what systemd-analyze printed when it printed anything: a CI job cannot be asked afterwards.
analyze_is_silent() {
	local said
	said="$(analyze_units)"
	[ -z "$said" ] && return 0
	printf '%s\n' "$said" | head -n 8 | sed 's/^/      systemd-analyze: /'
	return 1
}
check 'a warning about a unit of the host is not ours, one about a file of ours is' equals \
	"$(printf '%s\n' '/usr/lib/systemd/system/xfs_scrub_all.service:26: Support for option CPUAccounting= has been removed' \
		'/etc/systemd/system/other.service:3: Unknown key' "$FIX/analyze/x.conf:4: Unknown key 'Nope' in section 'Service'" | drop_host_noise)" \
	"$FIX/analyze/x.conf:4: Unknown key 'Nope' in section 'Service'"
if command -v systemd-analyze > /dev/null 2>&1; then
	check 'systemd-analyze accepts every key of the drop-in and of the two units' analyze_is_silent
	check 'negative control: systemd-analyze names a key it does not know' grep -q 'Unknown key' <<< "$(analyze_units '[Service]
NoNewPrivilegez=yes')"
else
	skip 'systemd-analyze is not installed'
fi

# The check names the user the runner was installed with.
new_host
sed 's|^User=runner$|User=builder|; s|/home/runner/|/home/builder/|g' "$(unit_path "$RUNNER_UNIT")" > "$FIX/unit.builder"
cp "$FIX/unit.builder" "$(unit_path "$RUNNER_UNIT")"
mv "$ROOT_DIR/home/runner" "$ROOT_DIR/home/builder"
inst --runner-user builder
check 'the install for another runner user succeeds' equals "$RC" 0
check 'and the group check names that user' grep -qF "! id -nG builder | grep -qwE" "$ROOT_DIR/etc/systemd/system/$RUNNER_UNIT.d/10-hardening.conf"
refute 'and not the default one' grep -qF 'id -nG runner ' "$ROOT_DIR/etc/systemd/system/$RUNNER_UNIT.d/10-hardening.conf"

# ---- 5. idempotent, and a change is backed up and rolled back --------------------------------------------------------------------------------
echo "$TEST_NAME: idempotence and rollback"
new_host
cp -p "$ROOT_DIR/home/runner/actions-runner/.path" "$FIX/path.original"
cp -p "$(unit_path "$RUNNER_UNIT")" "$FIX/unit.original"
inst
DROPIN="$ROOT_DIR/etc/systemd/system/$RUNNER_UNIT.d/10-hardening.conf"
cp "$DROPIN" "$FIX/dropin.good"
after_first="$(snapshot "$ROOT_DIR")"
live_after_first="$(snapshot "$ROOT_DIR" live)"
inst
check 'the second run succeeds' equals "$RC" 0
check 'and changes nothing at all (files, modes, contents)' equals "$(snapshot "$ROOT_DIR")" "$after_first"
refute 'and wrote no file' output_has '  wrote '
check 'and says so' output_has 'unchanged  /etc/systemd/system/actions.runner.Axiumine.example-runner.service.d/10-hardening.conf'
printf 'x\n' >> "$DROPIN"
refute 'negative control: the snapshot sees a changed file' equals "$(snapshot "$ROOT_DIR")" "$after_first"
cp "$FIX/dropin.good" "$DROPIN"

inst --hide-path /var/lib/qpanel
check 'an option change rewrites the drop-in' grep -qE '^InaccessiblePaths=.* -/var/lib/qpanel( |$)' "$DROPIN"
check 'and keeps the old one in the backup' grep -q "^replaced /etc/systemd/system/$RUNNER_UNIT.d/10-hardening.conf " "$ROOT_DIR/var/backups/qpanel-runner/manifest"
check 'a second run section is in the manifest' equals "$(grep -c '^run ' "$ROOT_DIR/var/backups/qpanel-runner/manifest")" 2

run "$INSTALL_PATH_UNDER_TEST" rollback --root "$ROOT_DIR"
check 'rollback of the last run succeeds' equals "$RC" 0
check 'and restores the previous drop-in' cmp -s "$FIX/dropin.good" "$DROPIN"
check 'and restarts the unit whose drop-in it restored, with no --unit' output_has "would run: systemctl restart $RUNNER_UNIT"
refute 'rollback does not undo the first run' test ! -e "$DROPIN"
check 'the tree (leaving the backups out) is the one after the first run again' equals "$(snapshot "$ROOT_DIR" live)" "$live_after_first"

run "$INSTALL_PATH_UNDER_TEST" rollback --root "$ROOT_DIR" --all
check 'rollback --all succeeds' equals "$RC" 0
check 'it removes the drop-in' test ! -e "$DROPIN"
check 'the user unit' test ! -e "$ROOT_DIR/etc/systemd/user/qpanel-runner-docker.service"
check 'the hooks' test ! -e "$ROOT_DIR/usr/local/libexec/qpanel-runner/job-completed.sh" -a ! -e "$ROOT_DIR/usr/local/libexec/qpanel-runner/stop-leftovers.sh"
check 'it puts the PATH file back as it was' cmp -s "$FIX/path.original" "$ROOT_DIR/home/runner/actions-runner/.path"
check 'the vendor unit is still as it was' cmp -s "$FIX/unit.original" "$(unit_path "$RUNNER_UNIT")"
check 'trivy and semgrep stay (a rollback keeps the tools)' test -x "$ROOT_DIR/home/runner/.local/bin/trivy"
rollback_leftovers() {
	(
		cd "$ROOT_DIR" || exit 1
		find . -type f -not -path './var/backups/*' -not -path './home/runner/.local/*' | sort
	)
}
original_files="$(cd "$ROOT_DIR" && sort <<< "$(printf '%s\n' ./etc/systemd/system/"$RUNNER_UNIT" \
	./home/runner/actions-runner/.runner ./home/runner/actions-runner/.credentials ./home/runner/actions-runner/.path ./home/runner/actions-runner/runsvc.sh)")"
check 'no file of the installer is left (outside the backups and the tools)' equals "$(rollback_leftovers)" "$original_files"
inst
check 'an install after a rollback works again' equals "$RC" 0
check 'with the same drop-in' drop_in_ok "$DROPIN"

run "$INSTALL_PATH_UNDER_TEST" status --root "$ROOT_DIR"
check 'status in the test mode succeeds' equals "$RC" 0
check 'and lists what is installed' output_has "installed:   /etc/systemd/system/$RUNNER_UNIT.d/10-hardening.conf"
check 'and trivy' output_has 'tool:        trivy present'

# A wrong checksum is never unpacked.
new_host
inst --trivy-sha256 "$(printf '0%.0s' {1..64})"
check 'a wrong --trivy-sha256 fails the install' test "$RC" -ne 0
check 'and names the checksum it found' output_has 'is not unpacked'
refute 'and nothing was unpacked' test -e "$ROOT_DIR/home/runner/.local/bin/trivy"
# The same flag with the uppercase form of the right one is accepted (hex is hex).
new_host
inst --trivy-sha256 "${TRIVY_SHA^^}"
check 'an upper case checksum that matches is accepted' equals "$RC" 0

# ---- 5a. semgrep: the tool state decides, so a moved pin upgrades an installed one ---------------------------------------------------------
# In the test mode pipx is only announced and the state file is what the installer remembers of the real run: a host that has
# `semgrep <older>` in it is upgraded by the next install (pipx --force), one that has the pinned version is left alone.
echo "$TEST_NAME: semgrep version"
new_host
TOOL_STATE="$ROOT_DIR/home/runner/.local/bin/.qpanel-runner-tools"
mkdir -p "$(dirname "$TOOL_STATE")"
printf 'semgrep %s\ntrivy %s\n' "$SEMGREP_OLDER" "$TRIVY_VERSION" > "$TOOL_STATE"
inst
check 'a host with the older semgrep installs the pinned one' equals "$RC" 0
check 'pipx is told the pinned version' output_has "pipx install semgrep==$SEMGREP_VERSION"
refute 'the older semgrep is not called unchanged' output_has "unchanged  semgrep $SEMGREP_OLDER"
printf 'semgrep %s\ntrivy %s\n' "$SEMGREP_VERSION" "$TRIVY_VERSION" > "$TOOL_STATE"
inst
check 'a host that has the pinned semgrep is left alone' output_has "unchanged  semgrep $SEMGREP_VERSION"
refute 'and pipx is not run' output_has 'pipx install semgrep'
inst --semgrep-version "$SEMGREP_OLDER"
check 'another pin than the recorded one is installed too, a downgrade included (the pin is exact)' output_has "pipx install semgrep==$SEMGREP_OLDER"

# ---- 5b. the options of the removed network guard ------------------------------------------------------------------------------------------------
# The owner's saved commands name them: accepted, said once, and without any effect.
echo "$TEST_NAME: options of the removed guard"
new_host
inst
cp "$ROOT_DIR/etc/systemd/system/$RUNNER_UNIT.d/10-hardening.conf" "$FIX/dropin.plain"
refute 'a run without them says nothing of a removed guard' output_has 'the network guard was removed'
PLAIN="$FIX/dropin.plain"
new_host
inst --lan-cidr "$LAN4" --lan-cidr 2001:db8:1::/48 --allow-lan-endpoint "$ENDPOINT4:5432" --allow-lan-endpoint "$ENDPOINT4:6000" --allow-host-port 1
DROPIN="$ROOT_DIR/etc/systemd/system/$RUNNER_UNIT.d/10-hardening.conf"
check 'the old options are accepted' equals "$RC" 0
check 'one line says the guard was removed' equals "$(grep -c 'the network guard was removed' "$FIX/out")" 1
check 'and names what it ignores' output_has 'ignored: --allow-host-port --allow-lan-endpoint --lan-cidr:'
check 'the drop-in is the one of a run without them' cmp -s "$PLAIN" "$DROPIN"
refute 'and no settings of a guard are written' test -e "$ROOT_DIR/etc/qpanel-runner"
refute 'negative control: the address of an ignored option would be seen in a drop-in that used it' \
	cmp -s "$PLAIN" <(cat "$DROPIN"; echo "IPAddressAllow=$ENDPOINT4")
inst --lan-cidr
check 'an old option with no value is still a usage error' equals "$RC" 1

# ---- 6. a host that still has the guard -------------------------------------------------------------------------------------------------------------
# As the installer with the guard left it: three runner units with their drop-ins, the guard unit, script and settings, and the
# manifest of that run.
echo "$TEST_NAME: removing the guard"
UNIT2=actions.runner.Axiumine.example-runner-2.service
UNIT3=actions.runner.Axiumine.example-runner-3.service
GUARDED_UNITS=("$RUNNER_UNIT" "$UNIT2" "$UNIT3")
dropin_of() { printf '%s/etc/systemd/system/%s.d/10-hardening.conf' "$ROOT_DIR" "$1"; }
GUARD_FILES=(etc/systemd/system/qpanel-runner-guard.service usr/local/libexec/qpanel-runner/guard.sh etc/qpanel-runner/guard.conf)
guard_whole() {
	local file
	for file in "${GUARD_FILES[@]}"; do [ -f "$ROOT_DIR/$file" ] || return 1; done
}
guard_gone() {
	local file
	for file in "${GUARD_FILES[@]}"; do [ ! -e "$ROOT_DIR/$file" ] || return 1; done
}
guarded_host() {
	local n unit file
	new_host
	for n in 2 3; do
		sed "s|/actions-runner|/actions-runner-$n|g" "$(unit_path "$RUNNER_UNIT")" > "$(unit_path "actions.runner.Axiumine.example-runner-$n.service")"
		cp -Rp "$ROOT_DIR/home/runner/actions-runner" "$ROOT_DIR/home/runner/actions-runner-$n"
	done
	for unit in "${GUARDED_UNITS[@]}"; do inst --unit "$unit"; done
	# The guard lines go in once every unit has its drop-in: an install rewrites all of them.
	for unit in "${GUARDED_UNITS[@]}"; do
		file="$(dropin_of "$unit")"
		sed -i -e '/^\[Unit\]$/a Requires=qpanel-runner-guard.service\nAfter=qpanel-runner-guard.service' \
			-e 's|^ExecStartPre=.*|ExecStartPre=+/usr/local/libexec/qpanel-runner/guard.sh preflight|' "$file"
		printf 'IPAddressAllow=localhost\nIPAddressAllow=198.51.100.53\nIPAddressDeny=192.0.2.0/24 10.0.0.0/8\n' >> "$file"
	done
	mkdir -p "$ROOT_DIR/etc/qpanel-runner"
	printf '# qpanel-runner-managed\n[Unit]\nDescription=egress guard\n' > "$ROOT_DIR/etc/systemd/system/qpanel-runner-guard.service"
	printf '#!/bin/sh\n# qpanel-runner-managed\n' > "$ROOT_DIR/usr/local/libexec/qpanel-runner/guard.sh"
	printf '# qpanel-runner-managed\nTABLE=qpanel_runner_guard\n' > "$ROOT_DIR/etc/qpanel-runner/guard.conf"
	rm -rf -- "${ROOT_DIR:?}/var/backups/qpanel-runner"
	mkdir -p "$ROOT_DIR/var/backups/qpanel-runner"
	{
		echo 'run 20260101T000000Z-1'
		for file in "${GUARD_FILES[@]}"; do echo "created /$file"; done
		for unit in "${GUARDED_UNITS[@]}"; do echo "created /etc/systemd/system/$unit.d/10-hardening.conf"; done
		echo 'enabled qpanel-runner-guard.service'
	} > "$ROOT_DIR/var/backups/qpanel-runner/manifest"
}
# line_of TEXT FILE: the number of the first line that holds TEXT.
line_of() { grep -nF -m 1 -- "$1" "$2" | cut -d: -f1; }
# in_order FILE TEXT...: each text is in the file, and after the one before it.
in_order() {
	local file="$1" last=0 text line
	shift
	for text in "$@"; do
		line="$(line_of "$text" "$file")"
		[ -n "$line" ] && [ "$line" -gt "$last" ] || { echo "    out of order or missing: $text" >&2; return 1; }
		last="$line"
	done
}
LIFT_ORDER=(
	"wrote      /etc/systemd/system/$UNIT3.d/10-hardening.conf"
	'would run: systemctl daemon-reload'
	'would run: systemctl set-property --runtime'
	'would run: systemctl disable --now qpanel-runner-guard.service'
	'would run: /usr/sbin/nft delete table inet qpanel_runner_guard'
	'removed    /etc/systemd/system/qpanel-runner-guard.service'
)

guarded_host
check 'the fixture is a guarded host' guard_whole
refute 'negative control: its drop-in is not free of guard lines' no_guard_lines "$(dropin_of "$UNIT2")"
before="$(snapshot "$ROOT_DIR")"
run "$INSTALL_PATH_UNDER_TEST" status --root "$ROOT_DIR"
check 'status on a guarded host succeeds' equals "$RC" 0
check 'and warns that the guard is still there' output_has 'the removed network guard is still here'
inst --dry-run
check 'a dry run on a guarded host succeeds' equals "$RC" 0
check 'it says it would stop the guard unit' output_has 'would run: systemctl disable --now qpanel-runner-guard.service'
check 'and remove its files' output_has 'would remove /usr/local/libexec/qpanel-runner/guard.sh'
check 'and changes nothing' equals "$(snapshot "$ROOT_DIR")" "$before"

inst
check 'the install over a guarded host succeeds, with three units and no --unit' equals "$RC" 0
for unit in "${GUARDED_UNITS[@]}"; do
	check "$unit: no address filter and no guard requirement is left" no_guard_lines "$(dropin_of "$unit")"
	check "$unit: the group check is there" grep -qF "! id -nG runner | grep -qwE" "$(dropin_of "$unit")"
	check "$unit: its IP filter is lifted while it runs" output_has "would run: systemctl set-property --runtime $unit IPAddressAllow=any"
done
check 'the drop-in of the first unit has every hardening key' drop_in_ok "$(dropin_of "$RUNNER_UNIT")"
check 'each drop-in keeps its own runner folder' grep -qx 'Environment=QPANEL_RUNNER_DIR=/home/runner/actions-runner-2' "$(dropin_of "$UNIT2")"
check 'drop-ins first, reload, live filter, then the unit, the table and the files' in_order "$FIX/out" "${LIFT_ORDER[@]}"
tac "$FIX/out" > "$FIX/out.reversed"
refute 'negative control: the reversed log fails the order check' quiet in_order "$FIX/out.reversed" "${LIFT_ORDER[@]}"
check 'the guard files are gone' guard_gone
refute 'and their folder' test -e "$ROOT_DIR/etc/qpanel-runner"
refute 'no unit is restarted for that' output_has 'systemctl restart'
refute 'nor stopped' output_has 'systemctl stop'
check 'and it says so' output_has 'not restarted: removing the network guard needs no restart'
after_lift="$(snapshot "$ROOT_DIR")"
inst
check 'a second run succeeds and changes nothing' equals "$RC:$(snapshot "$ROOT_DIR")" "0:$after_lift"
refute 'and has no guard to remove' output_has 'network guard'
run "$INSTALL_PATH_UNDER_TEST" status --root "$ROOT_DIR"
check 'status lists the drop-ins of the other units' output_has "installed:   /etc/systemd/system/$UNIT3.d/10-hardening.conf"
refute 'and warns of no guard' output_has 'still here'

run "$INSTALL_PATH_UNDER_TEST" rollback --root "$ROOT_DIR"
check 'rollback of the run that removed the guard succeeds' equals "$RC" 0
check 'it says it keeps the drop-in' output_has "kept       /etc/systemd/system/$UNIT2.d/10-hardening.conf (the network guard is not brought back)"
for unit in "${GUARDED_UNITS[@]}"; do
	check "$unit: rollback brings no guard line back" no_guard_lines "$(dropin_of "$unit")"
done
check 'nor a guard file' guard_gone
refute 'and restarts nothing' output_has 'systemctl restart'
run "$INSTALL_PATH_UNDER_TEST" rollback --root "$ROOT_DIR" --all
check 'rollback --all after it succeeds' equals "$RC" 0
refute 'no drop-in is left' test -e "$(dropin_of "$UNIT2")"
check 'and no guard file' guard_gone
refute 'and it does not try to stop a guard unit that is gone' output_has 'disable --now qpanel-runner-guard.service'

# Rollback on a host the new installer never ran on: the guard stays whole or goes whole.
guarded_host
printf 'run 20260102T000000Z-2\ncreated /etc/qpanel-runner/other\n' >> "$ROOT_DIR/var/backups/qpanel-runner/manifest"
run "$INSTALL_PATH_UNDER_TEST" rollback --root "$ROOT_DIR"
check 'a rollback that leaves units requiring the guard succeeds' equals "$RC" 0
check 'and leaves the guard whole' guard_whole
check 'and says why' output_has 'a unit still requires it'
run "$INSTALL_PATH_UNDER_TEST" rollback --root "$ROOT_DIR" --all
check 'rollback --all of a guarded host succeeds' equals "$RC" 0
check 'it removes the guard whole' guard_gone
refute 'and the drop-ins' test -e "$(dropin_of "$RUNNER_UNIT")"
check 'the units are reloaded without the requirement before the guard unit stops' in_order "$FIX/out" \
	'would run: systemctl daemon-reload' 'would run: systemctl disable --now qpanel-runner-guard.service'

# A drop-in of ours with no unit, or one that runs as root, cannot be rewritten: nothing is changed, the guard included.
guarded_host
rm -f -- "$(unit_path "$UNIT3")"
before="$(snapshot "$ROOT_DIR")"
inst --unit "$RUNNER_UNIT"
check 'a drop-in of ours whose unit is gone stops the run' equals "$RC" 1
check 'and says which' output_has "the unit $UNIT3 is not there"
check 'and changes nothing' equals "$(snapshot "$ROOT_DIR")" "$before"
sed 's/^User=runner$/User=root/' "$(unit_path "$RUNNER_UNIT")" > "$(unit_path "$UNIT3")"
before="$(snapshot "$ROOT_DIR")"
inst --unit "$RUNNER_UNIT"
check 'a drop-in of ours on a unit that runs as root is refused' equals "$RC" 2
check 'and changes nothing' equals "$(snapshot "$ROOT_DIR")" "$before"

# A guard unit that is not this installer's is nobody's to stop.
new_host
printf '[Unit]\nDescription=somebody else\n' > "$(unit_path qpanel-runner-guard.service)"
inst
check 'a foreign qpanel-runner-guard.service does not stop the install' equals "$RC" 0
check 'it is left as it was' grep -q 'somebody else' "$(unit_path qpanel-runner-guard.service)"
refute 'and is not disabled' output_has 'disable --now qpanel-runner-guard.service'

# ---- 7. the hook that empties the work folder ---------------------------------------------------------------------------------------------------
echo "$TEST_NAME: job-completed.sh"
# ⚠️ On CI this selftest runs inside a runner service: the hook would take that service for its own and stop the job's processes. Every
# run of the hook here reads a cgroup that is not a runner's, and the section of stop-leftovers.sh gives it a pretend one.
NOT_A_RUNNER="$(TMPDIR="$BASE_TMPDIR" mktemp -d)"
FIXTURES+=("$NOT_A_RUNNER")
printf '0::/user.slice/user-1000.slice/session-1.scope\n' > "$NOT_A_RUNNER/self.cgroup"
export QPANEL_LEFTOVER_SELF_CGROUP="$NOT_A_RUNNER/self.cgroup"
hook_host() {
	FIX="$(TMPDIR="$BASE_TMPDIR" mktemp -d)"
	FIX="$(cd "$FIX" && pwd -P)"
	FIXTURES+=("$FIX")
	HK="$FIX/hk/home/runner/actions-runner"
	mkdir -p "$HK/_work/repo/repo" "$HK/_work/_temp" "$HK/_work/_actions/x/y" "$HK/_work/_tool/node" "$HK/_work/.hidden" "$FIX/outside" "$HK/_diag"
	: > "$HK/.runner"
	: > "$HK/_work/repo/repo/file"
	: > "$HK/_work/_temp/keep-me"
	: > "$HK/_work/_actions/x/y/action.yml"
	: > "$HK/_work/..odd"
	: > "$HK/_diag/log"
	: > "$FIX/outside/precious"
	ln -s "$FIX/outside" "$HK/_work/link-to-outside"
}
# hook DIR WORK: the hook with those two variables; @HK@ and @OUT@ in them mean the fixture's runner folder and a folder beside it.
hook() {
	local dir="${1//@HK@/$HK}" work="${2//@HK@/$HK}"
	dir="${dir//@OUT@/$FIX/outside}"
	work="${work//@OUT@/$FIX/outside}"
	QPANEL_RUNNER_DIR="$dir" QPANEL_RUNNER_WORK="$work" "$HOOK" > "$FIX/out" 2>&1
	RC=$?
}
work_is_clean() { [ "$(find "$HK/_work" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | tr '\n' ' ')" = '_temp ' ]; }
hook_host
hook @HK@ @HK@/_work
check 'the hook succeeds' equals "$RC" 0
check 'the checkout, the actions, the tool cache, hidden files and a link are gone, and only _temp is left' work_is_clean
check 'the runner'"'"'s _temp stays (it is still using it)' test -e "$HK/_work/_temp/keep-me"
check 'the target of a link is not followed' test -e "$FIX/outside/precious"
check 'the runner'"'"'s own folders are not touched' test -e "$HK/_diag/log" -a -e "$HK/.runner"
hook @HK@ @HK@/_work
check 'a second run, with nothing left, succeeds' equals "$RC" 0
: > "$HK/_work/straggler"
refute 'negative control: the leftover check sees a file that was not removed' work_is_clean

refuse_hook() {
	local label="$1"
	hook_host
	hook "$2" "$3"
	check "refused: $label" test "$RC" -ne 0
	check "and nothing was deleted: $label" test -e "$HK/_work/repo/repo/file" -a -e "$HK/_work/_actions/x/y/action.yml"
}
refuse_hook 'a relative runner folder' 'home/runner/actions-runner' @HK@/_work
refuse_hook 'a relative work folder' @HK@ '_work'
refuse_hook 'a work folder outside the runner folder' @HK@ @OUT@
refuse_hook 'a work folder that is the runner folder' @HK@ @HK@
refuse_hook 'a dot dot segment' @HK@ @HK@/_work/../_work
refuse_hook 'a work folder two levels down' @HK@ @HK@/_work/repo
refuse_hook 'the root' / /
refuse_hook 'a runner folder too close to the root' /tmp /tmp/_work
refuse_hook 'a name with a space' @HK@ '@HK@/_wo rk'
hook_host
rm -f -- "$HK/.runner"
hook @HK@ @HK@/_work
check 'refused: a folder with no .runner file' test "$RC" -ne 0
check 'and nothing was deleted: a folder with no .runner file' test -e "$HK/_work/repo/repo/file"
hook_host
rm -rf -- "${HK:?}/_work"
ln -s "$FIX/outside" "$HK/_work"
hook @HK@ @HK@/_work
check 'refused: a work folder that is a link' test "$RC" -ne 0
check 'and its target is untouched' test -e "$FIX/outside/precious"
hook_host
QPANEL_RUNNER_DIR='' QPANEL_RUNNER_WORK='' "$HOOK" > "$FIX/out" 2>&1
check 'refused: no variables at all' test "$?" -ne 0

# ---- 8. the script that stops what a job left running ----------------------------------------------------------------------------------------
echo "$TEST_NAME: stop-leftovers.sh"
STOP="$RUNNER_OPS/stop-leftovers.sh"
LEFT="$(TMPDIR="$BASE_TMPDIR" mktemp -d)"
FIXTURES+=("$LEFT")
UNIT_CG=system.slice/actions.runner.Axiumine.example-runner.service
mkdir -p "$LEFT/cg/$UNIT_CG/sub"
printf '0::/%s\n' "$UNIT_CG" > "$LEFT/runner.cgroup"
# Real processes, so that they can be stopped: a job's leftover, one that ignores SIGTERM, one in a sub-group, and the runner's own.
sleep 300 &
leftover=$!
bash -c 'trap "" TERM; exec sleep 301' &
stubborn=$!
sleep 302 &
nested=$!
bash -c 'exec -a /opt/runner/bin/Runner.Listener sleep 303' &
listener=$!
bash -c 'exec -a /opt/runner/bin/Runner.Worker sleep 304' &
worker=$!
bash -c 'exec -a runsvc.sh sleep 305' &
wrapper=$!
sleep 1
printf '%s\n' "$leftover" "$stubborn" "$listener" "$worker" "$wrapper" > "$LEFT/cg/$UNIT_CG/cgroup.procs"
printf '%s\n' "$nested" > "$LEFT/cg/$UNIT_CG/sub/cgroup.procs"
alive() { kill -0 "$1" 2> /dev/null && ! grep -q '^State:.*Z' "/proc/$1/status" 2> /dev/null; }
# SIGKILL is not synchronous: a killed process may take a moment to leave the process table.
gone() {
	local i
	for i in {1..20}; do
		alive "$1" || return 0
		sleep 0.1
	done
	return 1
}
stop_run() {
	QPANEL_LEFTOVER_CGROUP_ROOT="$LEFT/cg" QPANEL_LEFTOVER_SELF_CGROUP="$1" QPANEL_LEFTOVER_GRACE=2 bash "$STOP" > "$LEFT/out" 2>&1
	RC=$?
}
# Outside a runner service: the listed processes are left alone.
stop_run "$NOT_A_RUNNER/self.cgroup"
check 'outside a runner service it ends with status 0' equals "$RC" 0
check 'outside a runner service nothing is stopped' alive "$leftover"
# Inside one.
stop_run "$LEFT/runner.cgroup"
check 'it ends with status 0' equals "$RC" 0
check 'it stops a process the job left' gone "$leftover"
check 'it kills one that ignores SIGTERM' gone "$stubborn"
check 'it stops one in a sub-group of the unit' gone "$nested"
check 'it keeps the runner'"'"'s listener' alive "$listener"
check 'it keeps the runner'"'"'s worker' alive "$worker"
check 'it keeps the service wrapper' alive "$wrapper"
check 'it keeps the shell that runs it and this one' alive "$$"
check 'it says how many it stopped' grep -q '^stop-leftovers: 3 process(es) stopped$' "$LEFT/out"
check 'it prints names, never a command line' grep -q '^stop-leftovers: stopping sleep (pid ' "$LEFT/out"
refute 'no argument of a stopped process is printed' grep -qE 'sleep 30[0-9]' "$LEFT/out"
stop_run "$LEFT/runner.cgroup"
check 'a second run finds nothing left' grep -q '^stop-leftovers: nothing left running$' "$LEFT/out"
kill "$listener" "$worker" "$wrapper" 2> /dev/null
wait 2> /dev/null

# ---- 9. prove-isolation.sh -------------------------------------------------------------------------------------------------------------------------
echo "$TEST_NAME: prove-isolation.sh"
run runner/prove-isolation.sh --selftest
check 'its own selftest passes (fakes: a hardened runner passes, each broken promise fails)' equals "$RC" 0
check 'and reports how many' output_has 'prove-isolation selftest: '
run runner/prove-isolation.sh --lan-host 192.0.2.50
check 'it checks no network: a LAN option is unknown (status 2)' equals "$RC" 2

finish
