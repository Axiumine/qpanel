#!/bin/sh
# Prints, on stdout, the path of an nginx binary this machine can run, fetching Debian's own
# package for it when there is none. Called by run.sh when the PATH has no nginx and NGINX_BIN is
# not set; it is not part of the configuration and installs nothing.
#
#   NGINX_BIN=$(nginx/test/fetch-nginx.sh)
#
# What it does, without root and without Docker:
#   1. asks apt which nginx it would install (`apt-cache policy`) and keys a cache folder on that
#      version: ${XDG_CACHE_HOME:-~/.cache}/qpanel/nginx/<version>/ ;
#   2. if the folder already holds a binary that runs, prints its path and stops (the second run is
#      instant and needs no network);
#   3. otherwise `apt-get download nginx=<version>` into a new, empty folder, `dpkg-deb -x` into
#      another, checks the binary runs, and moves the tree into the cache in one rename.
#
# `apt-get download` checks the package against the signed index of the configured archive, the
# way an install does; nothing is unpacked outside the cache, nothing is installed, and the
# service the package would register is never created. The package is `nginx` itself: its
# `/usr/sbin/nginx` is the whole of what the suite uses (the suite brings its own configuration,
# `mime.types` and certificate).
#
# Everything but the path goes to stderr. Exit 127 with a message when it cannot: not Debian-like
# (no apt-get), no network the first time, or a binary that does not run (a missing shared library).
#
# Needs: apt-get, apt-cache, dpkg-deb, and the network for the first run only.

set -eu

say() { printf 'fetch-nginx: %s\n' "$*" >&2; }

fail() {
	say "$*"
	say 'Install nginx (Debian 13: the nginx package; its service may stay stopped), or set NGINX_BIN to a binary.'
	exit 127
}

for tool in apt-get apt-cache dpkg-deb; do
	command -v "$tool" >/dev/null 2>&1 || fail "no nginx found, and $tool is missing, so it cannot be fetched (this is not a Debian-like system)."
done

version=$(LC_ALL=C apt-cache policy nginx 2>/dev/null | awk '/^[[:space:]]*Candidate:/ { print $2; exit }')

case "$version" in
'' | '(none)') fail 'apt knows of no nginx package (an apt-get update may be needed).' ;;
esac

# A version holds `+`, `~` and sometimes `:`; the folder name keeps the first two.
root=${XDG_CACHE_HOME:-${HOME:?HOME is not set}/.cache}/qpanel/nginx
cache=$root/$(printf '%s' "$version" | tr ':' '_')
bin=$cache/usr/sbin/nginx

if [ -x "$bin" ] && "$bin" -v >/dev/null 2>&1; then
	printf '%s\n' "$bin"
	exit 0
fi

# A half-made cache entry is never reused: the tree below is moved into place whole, or not at all.
rm -rf "$cache"
mkdir -p "$root"
work=$(mktemp -d "$root/.fetch.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/deb" "$work/tree"

say "no nginx on this machine: fetching Debian's nginx $version (apt-get download, no root) into $cache"

# `apt-get download` writes into the working directory: a new, empty one, left again at once.
(cd "$work/deb" && apt-get download "nginx=$version" >&2) || fail "apt-get download nginx=$version failed (no network, or the archive no longer has that version)."

set -- "$work"/deb/nginx_*.deb
[ -f "$1" ] || fail 'apt-get download left no nginx package behind.'

dpkg-deb -x "$1" "$work/tree" || fail 'dpkg-deb could not unpack the nginx package.'

# A shared library the package expects and this machine lacks shows up here, not in the suite.
"$work/tree/usr/sbin/nginx" -v >/dev/null 2>&1 || fail 'the fetched nginx does not run on this machine (a shared library is missing?).'

# Another run may have filled the entry meanwhile: theirs is as good as ours, and `mv` onto an
# existing folder would nest instead of failing.
if [ ! -x "$bin" ]; then
	mv "$work/tree" "$cache"
fi

printf '%s\n' "$bin"
