#!/usr/bin/env bash
# shellcheck disable=SC2034  # a sourced file: its callers use these variables
# deploy-test-lib.sh — what the deploy self-tests share: deploy-selftest.sh, deploy-preflight-selftest.sh and
# deploy-rollback-selftest.sh. Sourced, never run. They are three files so that Gate 1 runs them at the same time: each case
# builds a fixture of its own, so a case can live in any of them. The pretend host is in ops-test-lib.sh.

: "${TEST_NAME:?set TEST_NAME before sourcing}"

# shellcheck source=ops-test-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/ops-test-lib.sh"

V1='20260101T000001Z-v1.0.0'
V2='20260102T000002Z-v1.1.0'
V3='20260103T000003Z-v1.2.0'
V4='20260104T000004Z-v1.3.0'
V5='20260105T000005Z-v1.4.0'

COMMIT=1111111111111111111111111111111111111111

# deploy <release name> <args…>: a deploy whose release gets that name. The commit the tag is expected to name is given unless
# the test gives its own (`--commit`), because every deploy has to (S-31).
deploy() {
	local name="$1"
	shift
	case " $* " in
	*' --commit '*) QPANEL_RELEASE_STAMP="${name%%-*}" run deploy/deploy.sh "$@" ;;
	*) QPANEL_RELEASE_STAMP="${name%%-*}" run deploy/deploy.sh "$@" --commit "$COMMIT" ;;
	esac
}

first_deploy() {
	deploy "$V1" prod v1.0.0 --migrate
	[ "$RC" -eq 0 ] || fail 'fixture: the first deploy'
	clear_logs
	rm -f "$FIX/ctl"/restarted.*
}

current() {
	basename "$(readlink -f "$QPANEL_ROOT/current" 2> /dev/null)"
}

published() {
	readlink "$QPANEL_WEB_ROOT/dist" 2> /dev/null
}

shared() { printf '%s' "$HOST/etc/qpanel/prod/shared.env"; }
