#!/bin/sh
# Entry point of the edge's suite. Run it from anywhere:
#
#   nginx/test/run.sh
#
# It starts the REAL configuration of this folder, under a throwaway prefix, against stand-in
# services, and asserts what comes out of the socket (test/suite.sh). `nginx -t` alone proves the
# file parses; this proves the cookie rewrite fires, each path reaches the service it names, the
# limits answer 429 and the logs hold no credential. Nothing is installed on the machine and
# nothing is written to the repository: every file lives under `mktemp -d` and is removed on exit.
#
# Two ways to get an nginx, chosen by NGINX_TEST_ENGINE:
#
#   native  (default)  an nginx binary, run as the current user on high ports, found in this order:
#                        1. NGINX_BIN, when set;
#                        2. `nginx` on the PATH;
#                        3. Debian's own package, fetched without root into
#                           ${XDG_CACHE_HOME:-~/.cache}/qpanel/nginx/<version>/ (test/fetch-nginx.sh:
#                           `apt-get download` and `dpkg-deb -x`, nothing installed, the cache reused
#                           from the second run on).
#                      Needs nginx >= 1.25.1 with the `ssl` and `v2` modules (Debian 13's package
#                      qualifies), plus bash, curl and openssl.
#   docker | podman    the official image, pinned by digest below, started for the run and thrown
#                      away. This is what CI uses (`.github/workflows/gates.yml`): the runners have
#                      Docker, and the workspace rule is that a developer machine does not (parent
#                      CLAUDE.md), so the container is never the silent fallback of the default.
#
# ⚠️ A run that cannot get an nginx FAILS (exit 127). A gate that steps aside when it cannot run
# is not a gate: the pre-push hook of the root repo calls this file and relies on that.
#
# ⚠️ The minimum is nginx 1.25.1 (`http2 on`), and 1.19.4 for `proxy_cookie_flags` and
# `ssl_reject_handshake`. The image below is the stable branch; raise the pin on purpose, by
# hand, and run the suite against the new one first (Dependabot cannot see this line):
#
#   NGINX_TEST_ENGINE=docker NGINX_TEST_IMAGE=nginx:<tag>@sha256:<digest> nginx/test/run.sh

set -eu

NGINX_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
ENGINE=${NGINX_TEST_ENGINE:-native}
IMAGE=${NGINX_TEST_IMAGE:-nginx:1.30.8-alpine@sha256:8eb04fe3b385090e9aa02961f77398ad09b6bf33ab07f6669a5bb7acce22c0d3}

case "$ENGINE" in
native)
	# An NGINX_BIN that was set must work: falling back to another binary behind its back would
	# test something else than what was asked for.
	if [ -n "${NGINX_BIN:-}" ]; then
		[ -x "$NGINX_BIN" ] || {
			echo "run.sh: NGINX_BIN ($NGINX_BIN) is not an executable file." >&2
			exit 127
		}
	else
		NGINX_BIN=$(command -v nginx || true)

		# Its own message says what failed. `||` keeps `set -e` from ending the script first.
		[ -n "$NGINX_BIN" ] || NGINX_BIN=$(sh "$NGINX_DIR/test/fetch-nginx.sh") || exit $?
	fi

	for tool in bash curl openssl; do
		command -v "$tool" >/dev/null 2>&1 || {
			echo "run.sh: $tool not found; the suite needs bash, curl and openssl." >&2
			exit 127
		}
	done

	echo "Testing $NGINX_DIR with $NGINX_BIN"
	NGINX_BIN=$NGINX_BIN exec bash "$NGINX_DIR/test/suite.sh"
	;;
docker | podman)
	command -v "$ENGINE" >/dev/null 2>&1 || {
		echo "run.sh: $ENGINE not found." >&2
		exit 127
	}

	echo "Testing $NGINX_DIR in $IMAGE ($ENGINE)"
	# The folder is mounted read-only; the image's alpine gets the three tools the suite needs.
	# Each is pinned to its line in that alpine (S-40): a patch release still installs, another line does not. Raise the pins with the
	# image's.
	exec "$ENGINE" run --rm \
		-v "$NGINX_DIR":/src:ro \
		-e NGINX_BIN=nginx \
		"$IMAGE" \
		sh -c 'apk add --no-cache "bash~=5.3" "curl~=8" "openssl~=3.5" >/dev/null && exec bash /src/test/suite.sh'
	;;
*)
	echo "run.sh: NGINX_TEST_ENGINE must be native, docker or podman (got '$ENGINE')." >&2
	exit 2
	;;
esac
