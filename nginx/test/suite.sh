#!/usr/bin/env bash
# The edge's suite. Run it through `test/run.sh`, which finds nginx (or starts the pinned image)
# and calls this file; running it directly works if NGINX_BIN names a binary.
#
# What it does, in this order:
#   1. copies the real files of this folder into a throwaway tree under `mktemp -d`, changing ONLY
#      what a host is allowed to differ in: the FHS paths (/var/log/nginx, the SPA root, the
#      certificate), the listen ports (high ones, so no root) and the services' ports (+20000, so
#      the services a developer may have running are not hit); after the copy it checks that none of
#      the original paths is left, so a substitution that missed cannot hide;
#   2. `nginx -t`, and no warning of any kind: a warning here is a directive that does nothing;
#   3. contract checks on the files (the services' ports, the log format's fields, the CSP);
#   4. starts nginx for real against four stand-in services (test/fake-backends.conf) and asserts
#      what a client receives: routing, methods, headers, cookies, the forwarded address, body limits,
#      the LAN rule, TLS, compression;
#   5. the rate limits, one fresh nginx per zone (a zone's counters live in the process);
#   6. the Sentry tunnel, off (nothing is forwarded) and on (the optional snippet installed and
#      filled in), against a stand-in ingest (test/fake-ingest.conf);
#   7. the logs: markers planted in a header, a cookie, a body, a query string and a referrer must
#      not be in any log file.
#
# ⚠️ This proves the CONFIGURATION. It does not prove the deployment: the certificate is a
# throwaway, every service is a stub, and the LAN range is the one the repository ships.
#
# ⚠️ Mutation-minded: every assertion is there because deleting the line it covers makes it fail.
# When a line is added to the configuration, add the assertion that would catch its deletion.

# SC2016: the single-quoted `$...` are nginx variables, searched for literally.
# SC2015: `pass` always succeeds, so `A && pass || fail` is an if-then-else here.
# shellcheck disable=SC2016,SC2015
set -u

SRC=$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
NGINX=${NGINX_BIN:-nginx}
HTTP_PORT=${NGINX_TEST_HTTP_PORT:-28080}
HTTPS_PORT=${NGINX_TEST_HTTPS_PORT:-28443}
NET_PORT=${NGINX_TEST_NET_PORT:-28091}
HOST=qpanel.example.internal

T=$(mktemp -d)
CONF=$T/conf
LOG=$T/log
WWW=$T/www
HDR=$T/probe.hdr
BODY=$T/probe.body
PASSED=0
FAILED=0
CURL_RC=0

stop_nginx() {
	[ -f "$T/nginx.pid" ] || return 0

	local pid i
	pid=$(cat "$T/nginx.pid" 2>/dev/null) || return 0
	kill -QUIT "$pid" 2>/dev/null || true

	for i in $(seq 1 50); do
		kill -0 "$pid" 2>/dev/null || break
		sleep 0.1
	done

	rm -f "$T/nginx.pid"
}

cleanup() {
	stop_nginx
	rm -rf "$T"
}
trap cleanup EXIT

die() {
	printf 'FAIL  %s\n' "$1" >&2
	exit 1
}

pass() {
	printf 'PASS  %s\n' "$1"
	PASSED=$((PASSED + 1))
}

fail() {
	printf 'FAIL  %s\n' "$1"
	FAILED=$((FAILED + 1))
}

# --------------------------------------------------------------------------------------
# 1. The throwaway tree
# --------------------------------------------------------------------------------------
command -v "$NGINX" >/dev/null 2>&1 || die "no nginx binary: $NGINX"

mkdir -p "$CONF/conf.d" "$CONF/snippets" "$CONF/sites-enabled" "$CONF/certs" "$LOG" "$WWW/assets" \
	"$T/prefix" "$T/tmp/body" "$T/tmp/proxy" "$T/tmp/fastcgi" "$T/tmp/uwsgi" "$T/tmp/scgi"

cp "$SRC/nginx.conf" "$CONF/nginx.conf"
cp "$SRC"/conf.d/*.conf "$CONF/conf.d/"
cp "$SRC"/snippets/*.conf "$CONF/snippets/"
cp "$SRC/sites-available/qpanel.conf" "$CONF/sites-enabled/qpanel.conf"
cp "$SRC/test/fake-backends.conf" "$CONF/conf.d/99-fake-backends.conf"

# Only what a host may differ in. The order matters for nothing, but each pattern is anchored on
# the full path so that it cannot rewrite a comment's prose by accident.
subst_user() {
	if [ "$(id -u)" = 0 ]; then
		sed -i 's#^user www-data;#user root;#' "$CONF/nginx.conf"
	else
		sed -i '/^user www-data;/d' "$CONF/nginx.conf"
	fi
}

subst_user
sed -i "s#^pid /run/nginx.pid;#pid $T/nginx.pid;#" "$CONF/nginx.conf"
# `auto` is one worker a core, and each takes async I/O events from a limit of the whole host (fs.aio-max-nr): on a CI server
# with many cores, beside other jobs, `io_setup()` fails and is logged at emerg. Two workers serve this suite.
sed -i 's#^worker_processes auto;#worker_processes 2;#' "$CONF/nginx.conf"

find "$CONF" -name '*.conf' -print0 | xargs -0 sed -i -E \
	-e "s#/var/log/nginx#$LOG#g" \
	-e "s#/srv/qpanel-admin/dist#$WWW#g" \
	-e "s#/etc/nginx/certs/qpanel\\.#$CONF/certs/qpanel.#g" \
	-e "s#^([[:space:]]*listen[[:space:]]+(\\[::\\]:)?)80([[:space:]]|;)#\\1$HTTP_PORT\\3#" \
	-e "s#^([[:space:]]*listen[[:space:]]+(\\[::\\]:)?)443([[:space:]]|;)#\\1$HTTPS_PORT\\3#" \
	-e "s#server 127\\.0\\.0\\.1:41(4[1-4]);#server 127.0.0.1:241\\1;#"

# No IPv6 in this kernel or container: the `[::]` listens cannot bind.
[ -e /proc/net/if_inet6 ] || find "$CONF" -name '*.conf' -print0 | xargs -0 sed -i '/listen \[::\]/d'

# What a real run adds on top of the repository's files, and nothing else:
#  - the temporary paths the compiled-in defaults would put under /var/lib/nginx, which a user
#    without root cannot create;
#  - `gzip on` at http level, so that the `gzip off` of the GraphQL snippet is what stops the
#    compression and not the absence of a `gzip on` anywhere (a distribution's nginx.conf has one).
cat >"$CONF/conf.d/98-test-overlay.conf" <<EOF
client_body_temp_path $T/tmp/body;
proxy_temp_path       $T/tmp/proxy;
fastcgi_temp_path     $T/tmp/fastcgi;
uwsgi_temp_path       $T/tmp/uwsgi;
scgi_temp_path        $T/tmp/scgi;
gzip       on;
gzip_types application/json text/plain;

# The client-network key (conf.d/17-client-network.conf) is a function of \$remote_addr, and a test on a loopback cannot connect from
# 2001:db8::1. So this listener, for the test only, takes the address from a header (`realip`, trusted from 127.0.0.1) and answers
# the key the zones would use. Nothing of it exists in a real run.
server {
  listen 127.0.0.1:$NET_PORT;
  set_real_ip_from 127.0.0.1;
  real_ip_header X-Test-Addr;
  location = /net { default_type text/plain; return 200 \$qpanel_client_net; }
}
EOF

cat >"$CONF/mime.types" <<'EOF'
types {
  text/html                  html;
  text/css                   css;
  application/javascript     js;
  application/json           json map;
  image/svg+xml              svg;
  text/plain                 txt;
}
EOF

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
	-subj "/CN=$HOST" -addext "subjectAltName=DNS:$HOST" \
	-keyout "$CONF/certs/qpanel.key" -out "$CONF/certs/qpanel.crt" >/dev/null 2>&1 ||
	die 'openssl could not make the throwaway certificate'

# The SPA's build, in miniature. `assets/app.js` is over `gzip_min_length` on purpose: "this file
# IS compressed" is the control for "the GraphQL answers are not".
pad() {
	local i
	for i in $(seq 1 40); do printf 'padding-to-clear-gzip-min-length-1024-%s\n' "$i"; done
}
printf '<!doctype html><title>qpanel-test-index</title>\n' >"$WWW/index.html"
{ printf 'console.log(1)\n'; pad; } >"$WWW/assets/app.js"
printf '{"version":3}\n' >"$WWW/assets/app.js.map"
printf 'hidden\n' >"$WWW/.hidden"

# Anything the substitutions above should have replaced and did not.
# (Comment lines are prose and keep the paths of a real host on purpose.)
leftover=$(grep -rnE '/var/log/nginx|/srv/qpanel-admin|/etc/nginx/certs|/run/nginx\.pid|www-data|127\.0\.0\.1:41(4[1-4])' "$CONF" |
	grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)
[ -z "$leftover" ] || die "a path of the repository survived the substitutions: $leftover"

NGX=("$NGINX" -p "$T/prefix" -c "$CONF/nginx.conf" -e "$LOG/error.log")

# --------------------------------------------------------------------------------------
# 2. Syntax
# --------------------------------------------------------------------------------------
echo '==================================================================='
"$NGINX" -v 2>&1
echo '==================================================================='

# ⚠️ Run it, then test $?: `nginx -t | sed` would report sed's status, which is 0 whatever nginx
# thought, and the gate would print PASS over an [emerg].
"${NGX[@]}" -t >"$T/nginx-t.out" 2>&1
rc=$?
sed 's/^/  /' "$T/nginx-t.out"

if [ "$rc" -ne 0 ]; then
	die 'nginx -t: the configuration does not load. Nothing else was run.'
fi

pass 'nginx -t'

# A warning is a directive that does nothing, or a default that is not the one meant.
if grep -qE '\[(warn|alert|emerg|crit)\]' "$T/nginx-t.out"; then
	fail 'nginx -t printed a warning'
else
	pass 'nginx -t printed no warning'
fi

"${NGX[@]}" -T 2>/dev/null | sed '/^[[:space:]]*#/d' >"$T/dump.conf"

# --------------------------------------------------------------------------------------
# 3. Contract checks on the configuration itself
# --------------------------------------------------------------------------------------
dump_has() {
	if grep -qF -- "$2" "$T/dump.conf"; then pass "$1"; else fail "$1 (missing: $2)"; fi
}

dump_lacks() {
	if grep -qF -- "$2" "$T/dump.conf"; then fail "$1 (found: $2)"; else pass "$1"; fi
}

dump_has 'TLS 1.2 and 1.3 only' 'ssl_protocols TLSv1.2 TLSv1.3;'
dump_has 'only ECDHE AEAD suites' 'ssl_ciphers ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305;'
dump_lacks 'no zone is keyed on the full address' '$binary_remote_addr'
dump_has 'the login zone is keyed on the client network' 'limit_req_zone $qpanel_client_net zone=qpanel_auth:1m rate=6r/m;'
dump_has 'the connection zone is keyed on the client network' 'limit_conn_zone $qpanel_client_net zone=qpanel_conn:1m;'
dump_has 'session tickets off' 'ssl_session_tickets off;'
dump_has 'server_tokens off' 'server_tokens off;'
dump_has 'the Secure rewrite is configured' 'proxy_cookie_flags ~ secure httponly samesite=strict;'
dump_has 'no response is spooled to disk' 'proxy_max_temp_file_size 0;'
dump_has 'HTTP/2 on' 'http2 on;'
dump_has '443 is a TLS listener with a catch-all' 'ssl_reject_handshake on;'
dump_lacks 'X-Forwarded-For is set, never appended to' '$proxy_add_x_forwarded_for'
dump_has 'X-Forwarded-For is the socket address' 'proxy_set_header X-Forwarded-For $remote_addr;'
dump_lacks 'no cache is configured' 'proxy_cache '
dump_lacks 'Set-Cookie is never ignored' 'proxy_ignore_headers'
dump_lacks 'nothing falls back to the combined format' 'combined'
dump_has 'the resource body limit is the service BODY_LIMIT' 'client_max_body_size 256k;'
dump_has 'the resource body never reaches the disk' 'client_body_buffer_size 256k;'
dump_has 'every other body is held in memory too' 'client_body_buffer_size 16k;'
dump_has 'the other endpoints take 16 KB' 'client_max_body_size 16k;'
dump_has 'an address holds at most 32 connections' 'limit_conn qpanel_conn 32;'
dump_has 'the Sentry tunnel is held to 30 a minute' 'zone=qpanel_sentry:1m rate=30r/m;'

# An error log written to a file only where no query string can be: nginx.conf's own, and the proxied
# endpoints (conf.d/05-logging.conf).
files=$(grep -rhE '^[[:space:]]*error_log[[:space:]]' "$SRC/nginx.conf" "$SRC/conf.d" "$SRC/snippets" "$SRC/sites-available" |
	grep -vE 'error_log[[:space:]]+/dev/null emerg;' | awk '{ print $2 }' | sort | tr '\n' ' ')
[ "$files" = '/var/log/nginx/error.log /var/log/nginx/qpanel.error.log ' ] && pass 'two error_log lines write a file' ||
	fail "an error_log writes a file where it may hold a query string: $files"

# The access-log format, whole: it is a whitelist, so what must never be in it is checked field by
# field. `$request_uri` itself is read only by the map; the format logs the map's result.
awk '/log_format qpanel_access/ { on = 1 } on { print } on && /;[[:space:]]*$/ { exit }' "$T/dump.conf" >"$T/log_format.txt"
[ -s "$T/log_format.txt" ] || die 'the qpanel_access log format is not in the dump'

for field in '$http_authorization' '$http_cookie' '$request_body' '$http_referer' '$args' '$query_string' '$request_uri' '$uri'; do
	if grep -qF -- "$field" "$T/log_format.txt"; then fail "log format must not name $field"; else pass "log format does not name $field"; fi
done

if grep -qE '\$request([^_[:alnum:]]|$)' "$T/log_format.txt"; then
	fail 'log format must not name $request (the raw request line, query string included)'
else
	pass 'log format does not name $request'
fi

# Every access_log of the tree names the format. A bare `access_log path;` is `combined`.
bad_logs=$(grep -E '^[[:space:]]*access_log[[:space:]]' "$T/dump.conf" | grep -vE 'access_log[[:space:]]+off;|qpanel_access;' || true)
[ -z "$bad_logs" ] && pass 'every access_log names the qpanel_access format' || fail "an access_log has another format: $bad_logs"

# The services' ports are the workspace's contract (parent CLAUDE.md): checked on the files as
# committed, before the suite's own +20000.
for pair in 'public_authorization:4141' 'admin_authorization:4142' 'admin_resource:4143' 'logout:4144'; do
	name=${pair%%:*}
	port=${pair##*:}

	if grep -qE "upstream qpanel_$name +\\{ server 127\\.0\\.0\\.1:$port;" "$SRC/conf.d/10-upstreams.conf"; then
		pass "upstream qpanel_$name is port $port"
	else
		fail "upstream qpanel_$name is not port $port"
	fi
done

# The SPA's own paths, when the sibling checkout is there (it is not in CI: the submodules are
# private there). A SKIP is printed, never a pass.
ENDPOINTS=$SRC/../qpanel-admin/src/api/endpointPaths.ts
if [ -f "$ENDPOINTS" ]; then
	for path in /public-authorization /admin-authenticated-authorization /admin-authenticated-resource /logout; do
		if grep -qF "'$path'" "$ENDPOINTS" && grep -qE "location = $path \\{" "$SRC/sites-available/qpanel.conf"; then
			pass "the SPA and the virtual host agree on $path"
		else
			fail "the SPA's endpointPaths.ts and sites-available/qpanel.conf disagree on $path"
		fi
	done
else
	echo 'SKIP  the SPA endpoint paths: qpanel-admin is not checked out beside this folder'
fi

# --------------------------------------------------------------------------------------
# 4. Behaviour
# --------------------------------------------------------------------------------------
start_nginx() {
	local i
	"${NGX[@]}" >"$T/nginx-start.out" 2>&1 || {
		cat "$T/nginx-start.out" >&2
		die 'nginx did not start'
	}

	for i in $(seq 1 50); do
		curl -sk --resolve "$HOST:$HTTPS_PORT:127.0.0.1" -o /dev/null "https://$HOST:$HTTPS_PORT/robots.txt" 2>/dev/null && return 0
		sleep 0.1
	done

	die 'nginx started but does not answer'
}

restart_nginx() {
	stop_nginx
	start_nginx
}

start_nginx

# probe METHOD PATH [curl args...]: one HTTPS request to the panel, the answer in $HDR and $BODY.
probe() {
	local method=$1 path=$2
	shift 2

	local mode=(-X "$method")
	[ "$method" = HEAD ] && mode=(-I)

	rm -f "$HDR.raw" "$BODY"
	curl -sk --http1.1 --max-time 10 "${mode[@]}" -o "$BODY" -D "$HDR.raw" \
		--resolve "$HOST:$HTTPS_PORT:127.0.0.1" "$@" "https://$HOST:$HTTPS_PORT$path" 2>/dev/null
	CURL_RC=$?
	tr -d '\r' <"$HDR.raw" >"$HDR" 2>/dev/null || : >"$HDR"
	[ -e "$BODY" ] || : >"$BODY"
}

# post PATH [curl args...]: a small GraphQL POST.
post() {
	local path=$1
	shift
	# `Accept-Encoding: gzip` is what makes "the answer is not compressed" a test: without it nothing is.
	probe POST "$path" -H 'Content-Type: application/json' -H 'Accept-Encoding: gzip' --data-binary '{"query":"{ __typename }"}' "$@"
}

status() { awk 'NR == 1 { print $2 }' "$HDR"; }
header() { grep -i "^$1:" "$HDR" | head -1 | sed 's/^[^:]*: *//'; }
header_count() { grep -ci "^$1:" "$HDR" || true; }

assert_status() {
	if [ "$(status)" = "$2" ]; then pass "$1 -> $2"; else fail "$1 -> expected $2, got '$(status)' (curl rc $CURL_RC)"; fi
}

assert_body_has() {
	if grep -qF -- "$2" "$BODY"; then pass "$1"; else fail "$1 (body: $(head -c 160 "$BODY"))"; fi
}

assert_body_lacks() {
	if grep -qF -- "$2" "$BODY"; then fail "$1 (body has: $2)"; else pass "$1"; fi
}

assert_header() {
	if header "$2" | grep -qiF -- "$3"; then pass "$1"; else fail "$1 ($2: '$(header "$2")')"; fi
}

assert_header_is() {
	if [ "$(header "$2")" = "$3" ]; then pass "$1"; else fail "$1 ($2: '$(header "$2")', expected '$3')"; fi
}

assert_no_header() {
	if [ -z "$(header "$2")" ]; then pass "$1"; else fail "$1 ($2 was present: '$(header "$2")')"; fi
}

# The policy, written out here on purpose and not read from the snippet: a change to it must be a
# change to this line as well, which is the review.
CSP="default-src 'self'; img-src 'self' data: https://tile.openstreetmap.org; frame-ancestors 'none'; base-uri 'none'; form-action 'self'; object-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; font-src 'self'; connect-src 'self'; manifest-src 'self'; upgrade-insecure-requests"

assert_security_headers() {
	local label=$1

	assert_header_is "$label: HSTS" strict-transport-security 'max-age=31536000; includeSubDomains'
	assert_header_is "$label: nosniff" x-content-type-options 'nosniff'
	assert_header_is "$label: no referrer" referrer-policy 'no-referrer'
	assert_header_is "$label: COOP" cross-origin-opener-policy 'same-origin'
	assert_header_is "$label: CORP" cross-origin-resource-policy 'same-origin'
	assert_header_is "$label: robots" x-robots-tag 'noindex, nofollow, noarchive'
	assert_header "$label: permissions policy" permissions-policy 'camera=()'
	assert_header_is "$label: CSP, directive by directive" content-security-policy "$CSP"

	if [ "$(header_count content-security-policy)" = 1 ] && [ "$(header_count strict-transport-security)" = 1 ]; then
		pass "$label: CSP and HSTS appear once"
	else
		fail "$label: CSP or HSTS appears more or less than once"
	fi
}

# Every Set-Cookie of the last answer carries all three flags, and there are `$2` of them. An
# empty list is a failure, or a missing Set-Cookie would pass "none of them is unflagged".
assert_cookies_hardened() {
	local label=$1 expected=$2 n ok

	n=$(grep -ci '^set-cookie:' "$HDR" || true)
	ok=$(grep -i '^set-cookie:' "$HDR" | grep -i '; *secure' | grep -i '; *httponly' | grep -ci 'samesite=strict' || true)

	if [ "$n" = "$expected" ] && [ "$ok" = "$n" ]; then
		pass "$label: $n cookies, all Secure + HttpOnly + SameSite=Strict"
	else
		fail "$label: $ok of $n cookies carry all three flags (expected $expected)"
		grep -i '^set-cookie:' "$HDR" | sed 's/^/        /'
	fi

	# Each flag once: nginx adds a flag the application already set only if it is missing.
	if grep -i '^set-cookie:' "$HDR" | grep -qiE '(secure.*; *secure|httponly.*; *httponly)'; then
		fail "$label: a flag is duplicated"
	else
		pass "$label: no flag is duplicated"
	fi
}

echo
echo '--- The SPA'
probe GET /
assert_status 'GET /' 200
assert_body_has 'GET / serves the build' 'qpanel-test-index'
assert_header 'GET / is never cached' cache-control 'no-store'
assert_header_is 'Server header carries no version' server 'nginx'
assert_security_headers 'GET /'

probe GET /clients/42/edit
assert_status 'a client route falls back to index.html' 200
assert_body_has 'the fallback is the SPA' 'qpanel-test-index'
assert_security_headers 'SPA fallback'

probe GET '/confirm-email?token=not-a-real-token'
assert_status 'the email-confirmation page is the SPA' 200
assert_body_has 'the confirmation page is index.html' 'qpanel-test-index'

probe POST /clients/42 --data 'x=1'
assert_status 'a POST to a page is refused' 405
assert_security_headers 'a 405 from the static handler'

probe GET /assets/app.js -H 'Accept-Encoding: gzip'
assert_status 'GET /assets/app.js' 200
assert_header 'assets are immutable for a year' cache-control 'max-age=31536000, immutable'
[ "$(header_count cache-control)" = 1 ] && pass 'assets carry one Cache-Control' || fail 'assets carry more than one Cache-Control'
assert_header 'assets are compressed' content-encoding 'gzip'
assert_security_headers 'assets'

probe GET /assets/missing.js
assert_status 'a missing asset is a 404, not index.html' 404
assert_security_headers 'a 404'

probe GET /assets/app.js.map
assert_status 'source maps are not served' 403

probe GET /.hidden
assert_status 'dotfiles are not served' 403

probe GET /robots.txt
assert_status 'GET /robots.txt' 200
assert_body_has 'robots.txt disallows everything' 'Disallow: /'
assert_security_headers 'robots.txt'

echo
echo '--- The four GraphQL endpoints'
# `path|service|body marker`. The name each stand-in prints is the proof of which upstream a path reached.
ENDPOINTS_UNDER_TEST=(
	'/public-authorization|public_authorization'
	'/admin-authenticated-authorization|admin_authorization'
	'/admin-authenticated-resource|admin_resource'
	'/logout|logout'
)

for entry in "${ENDPOINTS_UNDER_TEST[@]}"; do
	path=${entry%%|*}
	name=${entry##*|}

	post "$path"
	assert_status "POST $path" 200
	assert_body_has "POST $path reaches the $name service" "BACKEND:$name "
	assert_security_headers "POST $path"
	assert_header_is "POST $path: answers are never kept" cache-control 'no-store'
	assert_no_header "POST $path: the answer is not compressed" content-encoding

	for method in GET PUT DELETE OPTIONS PATCH; do
		probe "$method" "$path"
		assert_status "$method $path" 405
		assert_header_is "$method $path names what is allowed" allow 'POST'
		assert_body_lacks "$method $path never reaches a service" 'BACKEND:'
	done

	post "$path" -H "Referer: https://$HOST/a-page"
	assert_status "POST $path with a referrer that has no query" 200

	probe HEAD "$path"
	assert_status "HEAD $path" 405
	assert_security_headers "405 on $path"

	# `location =` is an exact match: anything under the path is the SPA's, and a POST there is a 405.
	probe POST "$path/extra" -H 'Content-Type: application/json' --data '{}'
	assert_status "POST $path/extra is not an endpoint" 405
	assert_body_lacks "POST $path/extra never reaches a service" 'BACKEND:'
done

# Every proxied location of the virtual host, read from the file, so that a new one cannot be missed.
mapfile -t proxied < <(grep -oE '^  location = /[a-z-]+' "$SRC/sites-available/qpanel.conf" | awk '$3 != "/robots" { print $3 }')
[ "${#proxied[@]}" -ge 4 ] && pass "${#proxied[@]} proxied locations found in the virtual host" || fail 'the proxied locations were not found'
for path in "${proxied[@]}"; do
	post "$path?token=x"
	assert_status "POST $path with a query string" 400
	assert_body_lacks "a query string on $path never reaches a service" 'BACKEND:'
	assert_security_headers "400 on $path"
	post "$path" -H "Referer: https://$HOST/confirm-email?token=x"
	assert_status "POST $path with a query string in the referrer" 400
	assert_body_lacks "a referrer with a query on $path never reaches a service" 'BACKEND:'
done

# The domain service's own `Cache-Control` is replaced, not joined.
post /admin-authenticated-resource
if [ "$(header_count cache-control)" = 1 ] && ! header cache-control | grep -qi 'max-age=600'; then
	pass "the upstream's Cache-Control is replaced by no-store"
else
	fail "the answer carries the upstream's Cache-Control as well: '$(grep -i '^cache-control:' "$HDR" | tr '\n' '|')'"
fi

echo
echo '--- Cookies: the Secure flag is nginx'"'"'s'
# Control: a stand-in answers with the cookie as koa-utils writes it, unflagged. If this fails
# the suite is proving nothing about nginx.
raw=$(curl -s -D - -o /dev/null -X POST "http://127.0.0.1:24141/" | tr -d '\r' | grep -i '^set-cookie:')
if echo "$raw" | grep -qi 'secure'; then fail 'control: the stand-in already sets Secure'; else pass 'control: the stand-in sets no Secure flag itself'; fi

post /public-authorization
assert_cookies_hardened 'login' 2
post /admin-authenticated-authorization
assert_cookies_hardened 'refresh' 2
post /logout
assert_cookies_hardened 'logout (the cookies it clears)' 2

echo
echo '--- The services get nginx'"'"'s view of the client'
post /admin-authenticated-resource \
	-H 'X-Forwarded-For: 203.0.113.9' -H 'X-Real-IP: 203.0.113.8' \
	-H 'X-Forwarded-Proto: http' -H 'X-Forwarded-Host: evil.example' \
	-H 'Authorization: Bearer access:00000000-aaaa-bbbb-cccc-000000000000' \
	-H 'Cookie: refresh_token=xxxx; refresh_token.sig=yyyy'
assert_body_has 'X-Forwarded-For is the socket address, and the client one is gone' ' xff=127.0.0.1 '
assert_body_has 'X-Real-IP is the socket address' ' xri=127.0.0.1 '
assert_body_has 'X-Forwarded-Proto is https' ' proto=https '
assert_body_has 'Host is the panel name, without the port' " host=$HOST "
assert_body_has 'X-Forwarded-Host is the panel name' " fwdhost=$HOST "
assert_body_has 'the bearer token reaches the service' ' auth=Bearer access:00000000-aaaa-bbbb-cccc-000000000000 '
assert_body_has 'the cookie reaches the service' ' cookie=refresh_token=xxxx; refresh_token.sig=yyyy '
assert_body_has 'the service is never asked to compress, whatever the client asks' ' ae= pad='

echo
echo '--- Body limits'
head -c 20000 /dev/zero | tr '\0' 'a' >"$T/body-20k"
head -c 200000 /dev/zero | tr '\0' 'a' >"$T/body-200k"
head -c 300000 /dev/zero | tr '\0' 'a' >"$T/body-300k"

probe POST /public-authorization -H 'Content-Type: application/json' --data-binary "@$T/body-20k"
assert_status '20 KB to public-authorization' 413
assert_security_headers 'a 413'
probe POST /logout -H 'Content-Type: application/json' --data-binary "@$T/body-20k"
assert_status '20 KB to logout' 413
probe POST /admin-authenticated-authorization -H 'Content-Type: application/json' --data-binary "@$T/body-20k"
assert_status '20 KB to the refresh' 413
probe POST /admin-authenticated-resource -H 'Content-Type: application/json' --data-binary "@$T/body-200k"
assert_status '200 KB to the resource service (a registrar icon fits)' 200
probe POST /admin-authenticated-resource -H 'Content-Type: application/json' --data-binary "@$T/body-300k"
assert_status '300 KB to the resource service' 413

# nginx warns, at the level the error log runs at, when it spools a body to a temporary file.
if grep -q 'buffered to a temporary file' "$LOG/error.log" "$LOG/qpanel.error.log" 2>/dev/null; then fail 'a request body was written to the disk'; else pass 'no request body was written to the disk'; fi

echo
echo '--- Who may ask, and for what name'
# 127.0.0.2 is on this machine's loopback but not in the LAN range: it stands for a host outside it.
probe GET / --interface 127.0.0.2
assert_status 'a client outside the LAN range, over HTTPS' 403
probe GET /robots.txt --interface 127.0.0.2
assert_status 'a client outside the LAN range gets no robots.txt (a return)' 403
probe GET /logout --interface 127.0.0.2
assert_status 'a client outside the LAN range gets no 405 from an endpoint' 403
post /logout --interface 127.0.0.2
assert_status 'a client outside the LAN range cannot reach a service' 403
assert_body_lacks 'the service saw nothing of it' 'BACKEND:'

code=$(curl -s -o /dev/null -w '%{http_code}' --interface 127.0.0.2 --resolve "$HOST:$HTTP_PORT:127.0.0.1" "http://$HOST:$HTTP_PORT/")
[ "$code" = 403 ] && pass 'a client outside the LAN range, over HTTP' || fail "a client outside the LAN range over HTTP got $code"

curl -s -o /dev/null -D "$HDR.raw" --resolve "$HOST:$HTTP_PORT:127.0.0.1" "http://$HOST:$HTTP_PORT/clients?page=2"
tr -d '\r' <"$HDR.raw" >"$HDR"
assert_status 'HTTP redirects' 308
assert_header_is 'the redirect keeps the path and the query, and names the configured host' location "https://$HOST/clients?page=2"

code=$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: evil.example' "http://127.0.0.1:$HTTP_PORT/")
[ "$code" = 000 ] && pass 'another name on :80 gets no answer (444)' || fail "another name on :80 got $code"

code=$(curl -sk -o /dev/null -w '%{http_code}' --resolve "other.example:$HTTPS_PORT:127.0.0.1" "https://other.example:$HTTPS_PORT/")
[ "$code" = 000 ] && pass 'another name on :443 is refused at the handshake' || fail "another name on :443 got $code"

code=$(curl -sk -o /dev/null -w '%{http_code}' "https://127.0.0.1:$HTTPS_PORT/")
[ "$code" = 000 ] && pass 'the bare address on :443 is refused at the handshake' || fail "the bare address on :443 got $code"

echo
echo '--- TLS'
curl -sk --tlsv1.3 --resolve "$HOST:$HTTPS_PORT:127.0.0.1" -o /dev/null "https://$HOST:$HTTPS_PORT/" && pass 'TLS 1.3 is served' || fail 'TLS 1.3 is not served'
curl -sk --tlsv1.2 --tls-max 1.2 --resolve "$HOST:$HTTPS_PORT:127.0.0.1" -o /dev/null "https://$HOST:$HTTPS_PORT/" && pass 'TLS 1.2 is served' || fail 'TLS 1.2 is not served'
version=$(curl -sk --http2 --resolve "$HOST:$HTTPS_PORT:127.0.0.1" -o /dev/null -w '%{http_version}' "https://$HOST:$HTTPS_PORT/")
[ "$version" = 2 ] && pass 'HTTP/2 is negotiated' || fail "HTTP/2 is not negotiated (got $version)"

# What a TLS 1.2 client is offered (S-30). The certificate of the suite is ECDSA, so a CBC or a SHA-1 suite of that family is what nginx's
# default list (`HIGH:!aNULL:!MD5`) would have accepted. `@SECLEVEL=0` is only the client's: without it OpenSSL would refuse to ask.
tls12_cipher() {
	printf '' | openssl s_client -connect "127.0.0.1:$HTTPS_PORT" -servername "$HOST" -tls1_2 -cipher "$1" 2>/dev/null |
		sed -n 's/^ *Cipher *: *//p; s/^New, .*Cipher is //p' | head -1
}

[ "$(tls12_cipher ECDHE-ECDSA-AES128-GCM-SHA256)" = ECDHE-ECDSA-AES128-GCM-SHA256 ] &&
	pass 'TLS 1.2 serves ECDHE-ECDSA-AES128-GCM-SHA256' || fail 'TLS 1.2 does not serve ECDHE-ECDSA-AES128-GCM-SHA256'
[ "$(tls12_cipher ECDHE-ECDSA-CHACHA20-POLY1305)" = ECDHE-ECDSA-CHACHA20-POLY1305 ] &&
	pass 'TLS 1.2 serves ChaCha20-Poly1305' || fail 'TLS 1.2 does not serve ChaCha20-Poly1305'

for refused in 'ECDHE-ECDSA-AES128-SHA' 'ECDHE-ECDSA-AES256-SHA384' 'ECDHE-ECDSA-AES128-SHA256'; do
	got=$(tls12_cipher "$refused:@SECLEVEL=0")
	if [ -z "$got" ] || [ "$got" = '(NONE)' ] || [ "$got" = '0000' ]; then pass "TLS 1.2 refuses $refused"; else fail "TLS 1.2 served $refused as $got"; fi
done

# --------------------------------------------------------------------------------------
# 4b. The client network: what the zones are keyed on (S-15)
# --------------------------------------------------------------------------------------
echo
echo '--- Client network'

# The first four groups of an IPv6 address, each written without leading zeros, expanded here by arithmetic and not by the patterns
# of conf.d/17-client-network.conf: the two have to agree.
net64() {
	local text=${1,,} head tail groups=() before=() after=() zeros i
	case $text in
	*::*)
		head=${text%%::*}
		tail=${text#*::}
		;;
	*)
		head=$text
		tail=
		;;
	esac
	[ -z "$head" ] || IFS=: read -ra before <<<"$head"
	[ -z "$tail" ] || IFS=: read -ra after <<<"$tail"
	zeros=$((8 - ${#before[@]} - ${#after[@]}))
	groups=("${before[@]}")
	for ((i = 0; i < zeros; i++)); do groups+=(0); done
	groups+=("${after[@]}")
	printf '%x:%x:%x:%x' "$((16#${groups[0]}))" "$((16#${groups[1]}))" "$((16#${groups[2]}))" "$((16#${groups[3]}))"
}

client_net() {
	curl -s -H "X-Test-Addr: $1" "http://127.0.0.1:$NET_PORT/net"
}

for a in 192.0.2.7 10.0.0.1 198.51.100.254 203.0.113.1; do
	got=$(client_net "$a")
	[ "$got" = "$a" ] && pass "the network of IPv4 $a is itself" || fail "the network of IPv4 $a is $got"
done

got=$(client_net ::ffff:192.0.2.7)
[ "$got" = 192.0.2.7 ] && pass 'an IPv4-mapped address is its IPv4 address' || fail "an IPv4-mapped address is $got"

# Every shape of an address nginx can print: a `::` after 0 to 7 groups with 0 to 7 groups after it, and the eight-group form.
for a in \
	2001:db8:1:2:3:4:5:6 2001:db8:1:2:0:0:0:1 2001:DB8:A:B:C:D:E:F fe80:0:0:1:2:3:4:5 \
	2001:db8:1:2::5 2001:db8:1:2:: 2001:db8:1:2:3::6 2001:db8:1:2:3:4::7 1:2:3:4:5:6::8 a:b:c:d::1:2:3 \
	:: ::1 ::5 ::5:6 ::5:6:7 ::5:6:7:8 ::5:6:7:8:9 ::5:6:7:8:9:a ::5:6:7:8:9:a:b \
	1:: 1::5 1::5:6 1::5:6:7 1::5:6:7:8 1::5:6:7:8:9 1::5:6:7:8:9:a \
	2001:db8::1 2001:db8:: 2001:db8::5:6 2001:db8::5:6:7 2001:db8::5:6:7:8 2001:db8::5:6:7:8:9 \
	fe80::1 fe80::ffff:1:2:3:4 fe80::1:2:3:4:5 \
	2001:db8:1::5 2001:db8:1:: 2001:db8:1::5:6 2001:db8:1::5:6:7 2001:db8:1::5:6:7:8 \
	2001:db8:0:0:1:0:0:1 0:0:0:1:0:0:0:0 1:0:0:0:1:0:0:0 a:0:0:b:0:0:0:c 1:2:3:0:5:6:7:8 1:0:3:4:5:6:7:8 0:2:3:4:5:6:7:8 \
	2a00:1450:4002:419::200e 2a00:1450:4002:419:0:0:0:200e; do
	want=$(net64 "$a")
	got=$(client_net "$a")
	[ "$got" = "$want" ] && pass "the network of $a is $want" || fail "the network of $a is '$got', not $want"
done

# Hosts of one /64 share a key, hosts of two /64s do not: the point of the key.
a=$(client_net 2001:db8:1:2:aaaa:bbbb:cccc:dddd)
b=$(client_net 2001:db8:1:2::1)
c=$(client_net 2001:db8:1:3::1)
[ "$a" = "$b" ] && [ "$a" != "$c" ] && pass 'two hosts of one /64 share a key, and another /64 has its own' || fail "keys: $a $b $c"

got=$(curl -s "http://127.0.0.1:$NET_PORT/net")
[ "$got" = 127.0.0.1 ] && pass 'without the header the key is the socket address' || fail "the key of a plain connection is $got, not the socket address"

# --------------------------------------------------------------------------------------
# 5. The rate limits: a fresh nginx for each zone
# --------------------------------------------------------------------------------------
echo
echo '--- Rate limits'

# burst_codes PATH COUNT: COUNT POSTs in ONE curl process, so that they ride one connection in a
# few milliseconds and the zone's refill (one slot per 10 s, 2 s, 0.5 s) cannot matter much. Answers
# the status codes, space separated. The counter is a fragment, which curl expands and never sends: an
# endpoint refuses a query string.
burst_codes() {
	curl -sk --http1.1 --max-time 30 -X POST -H 'Content-Type: application/json' --data '{}' \
		--resolve "$HOST:$HTTPS_PORT:127.0.0.1" -o /dev/null -w '%{http_code} ' \
		"https://$HOST:$HTTPS_PORT$1#[1-$2]" 2>/dev/null
}

# assert_burst LABEL PATH COUNT MIN MAX: between MIN and MAX answers are not 429, the first of them
# in a row, and the rest are 429.
assert_burst() {
	local label=$1 codes ok limited first_limited i
	codes=$(burst_codes "$2" "$3")
	read -r -a arr <<<"$codes"

	ok=0
	limited=0
	first_limited=0
	for i in "${!arr[@]}"; do
		if [ "${arr[$i]}" = 429 ]; then
			limited=$((limited + 1))
			[ "$first_limited" = 0 ] && first_limited=$((i + 1))
		elif [ "$first_limited" = 0 ]; then
			ok=$((ok + 1))
		fi
	done

	if [ "$ok" -ge "$4" ] && [ "$ok" -le "$5" ] && [ "$limited" -ge 1 ] && [ $((ok + limited)) = "${#arr[@]}" ]; then
		pass "$label: $ok served, then $limited answered 429"
	else
		fail "$label: expected $4 to $5 served then 429, got: $codes"
	fi
}

restart_nginx
assert_burst 'public-authorization (6 a minute, burst 10)' /public-authorization 15 11 12
post /public-authorization
assert_status 'a request over the limit' 429
assert_security_headers 'a 429'
assert_header_is 'a 429 is never kept' cache-control 'no-store'
post /admin-authenticated-authorization
assert_status 'the refresh is a zone of its own: still served while the login is limited' 200
post /admin-authenticated-resource
assert_status 'the resource service is not limited by the login' 200
post /logout
assert_status 'logout is not limited by the login' 200

restart_nginx
assert_burst 'refresh (30 a minute, burst 20)' /admin-authenticated-authorization 30 21 22
post /public-authorization
assert_status 'the login is not limited by the refresh' 200

restart_nginx
assert_burst 'resource (120 a minute, burst 60)' /admin-authenticated-resource 90 61 66

restart_nginx
assert_burst 'logout (30 a minute, burst 10)' /logout 15 11 12

# --------------------------------------------------------------------------------------
# 6. The Sentry tunnel (optional: snippets/sentry-tunnel.conf)
# --------------------------------------------------------------------------------------
TUNNEL=/sentry-tunnel
INGEST=$T/ingest
INGEST_LOG=$INGEST/ingest.log
SNIPPET=$CONF/snippets/sentry-tunnel.conf
mkdir -p "$INGEST"

new_key=(-newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes)

self_signed() {
	openssl req -x509 "${new_key[@]}" -days 1 -subj "/CN=$2" -addext "$3" \
		-keyout "$INGEST/$1.key" -out "$INGEST/$1.crt" >/dev/null 2>&1 || die "openssl could not make $1"
}

# issue NAME ISSUER EXTENSION: a certificate of NAME signed by ISSUER.
issue() {
	printf '%s\n' "$3" >"$INGEST/$1.ext"
	openssl req "${new_key[@]}" -subj "/CN=$1" -keyout "$INGEST/$1.key" -out "$INGEST/$1.csr" >/dev/null 2>&1 &&
		openssl x509 -req -days 1 -in "$INGEST/$1.csr" -CA "$INGEST/$2.crt" -CAkey "$INGEST/$2.key" -CAcreateserial \
			-extfile "$INGEST/$1.ext" -out "$INGEST/$1.crt" >/dev/null 2>&1 || die "openssl could not make $1"
}

self_signed root 'qPanel test root' 'keyUsage=critical,keyCertSign'
issue int1 root 'basicConstraints=critical,CA:TRUE'
issue int2 int1 'basicConstraints=critical,CA:TRUE'
issue ingest.test int2 'subjectAltName=DNS:ingest.test'
cat "$INGEST/ingest.test.crt" "$INGEST/int2.crt" "$INGEST/int1.crt" >"$INGEST/chain.crt"
self_signed untrusted untrusted.test 'subjectAltName=DNS:untrusted.test'

sed "s#@T@#$T#g" "$SRC/test/fake-ingest.conf" >"$CONF/conf.d/97-fake-ingest.conf"

# ingest_seen: how many requests the stand-in has had.
ingest_seen() { if [ -f "$INGEST_LOG" ]; then wc -l <"$INGEST_LOG" | tr -d ' '; else echo 0; fi; }

# report PATH [curl args...]: a report as the SDK sends one.
report() {
	local path=$1
	shift
	probe POST "$path" -H 'Content-Type: text/plain;charset=UTF-8' --data-binary '{"dsn":"TUNNELBODY"}' "$@"
}

# The ingest log is written when the stand-in's request ends, a moment after the answer.
settle() { sleep 0.2; }

echo
echo '--- The Sentry tunnel, off (the default)'
[ ! -e "$SNIPPET" ] && pass 'the shipped snippets turn no tunnel on' || fail 'a sentry-tunnel.conf was installed with the snippets'
restart_nginx
report "$TUNNEL"
assert_status 'with no snippet a report is refused' 405
assert_security_headers 'the refused report'
probe GET "$TUNNEL"
assert_body_has 'with no snippet the path is an ordinary page of the SPA' 'qpanel-test-index'
settle
[ "$(ingest_seen)" = 0 ] && pass 'with no snippet nothing is forwarded' || fail 'something reached the ingest with the tunnel off'

echo
echo '--- The Sentry tunnel, snippet installed and not filled in'
cp "$SRC/snippets/sentry-tunnel.conf.example" "$SNIPPET"
sed -i "s#/etc/ssl/certs/ca-certificates\.crt#$INGEST/root.crt#" "$SNIPPET"
# Its own error log: the [emerg] it must print would otherwise be found by the "Logs" section.
if "$NGINX" -p "$T/prefix" -c "$CONF/nginx.conf" -e "$T/unfilled.log" -t >"$T/nginx-t.out" 2>&1; then
	fail 'nginx -t accepts the snippet with nothing filled in'
elif grep -q 'FILL_IN_DNS_SERVER' "$T/nginx-t.out"; then
	pass 'nginx -t refuses the snippet with nothing filled in, naming the value to fill'
else
	fail "nginx -t refuses the unfilled snippet for another reason: $(head -c 200 "$T/nginx-t.out")"
fi

# fill HOST: the snippet as the owner would fill it. No DNS is asked for a host that names an upstream
# (test/fake-ingest.conf), so the resolver's address is any.
fill() {
	cp "$SRC/snippets/sentry-tunnel.conf.example" "$SNIPPET"
	sed -i \
		-e "s#/etc/ssl/certs/ca-certificates\.crt#$INGEST/root.crt#" \
		-e 's#FILL_IN_DNS_SERVER#127.0.0.1#' \
		-e "s#ingest-host\.invalid;#$1;#" \
		-e 's#\(\$qpanel_sentry_project \)0;#\14242;#' \
		"$SNIPPET"
}

echo
echo '--- The Sentry tunnel, on'
fill ingest.test
"${NGX[@]}" -t >"$T/nginx-t.out" 2>&1 || { sed 's/^/  /' "$T/nginx-t.out"; die 'nginx -t with the tunnel on'; }
if grep -qE '\[(warn|alert|emerg|crit)\]' "$T/nginx-t.out"; then fail 'nginx -t with the tunnel on printed a warning'; else pass 'nginx -t with the tunnel on printed no warning'; fi
restart_nginx

report "$TUNNEL" \
	-H 'Cookie: refresh_token=TUNNELCOOKIE; refresh_token.sig=TUNNELSIG' \
	-H 'Authorization: Bearer access:TUNNELBEARER' \
	-H "Referer: https://$HOST/TUNNELREFERER" -H "Origin: https://$HOST" -H 'User-Agent: TUNNELAGENT' \
	-H 'X-Forwarded-For: 203.0.113.9' -H 'X-Real-IP: 203.0.113.8' -H 'X-Sentry-Auth: TUNNELAUTH' -H 'X-Custom: TUNNELCUSTOM'
assert_status 'a report is accepted' 200
assert_body_has 'the answer is the ingest'"'"'s' 'INGEST:accepted'
assert_security_headers 'a forwarded report'
assert_header_is 'a forwarded report is never kept' cache-control 'no-store'
[ "$(header_count cache-control)" = 1 ] && pass 'one Cache-Control on the tunnel' || fail 'the ingest'"'"'s Cache-Control is passed on'
[ "$(header_count x-content-type-options)" = 1 ] && pass 'one X-Content-Type-Options on the tunnel' || fail 'the ingest'"'"'s X-Content-Type-Options is passed on'
for name in set-cookie clear-site-data access-control-allow-origin alt-svc; do
	assert_no_header "the ingest cannot send $name" "$name"
done
assert_header_is 'the SDK reads the rate limits' x-sentry-rate-limits '60:error:organization'
assert_header_is 'the SDK reads Retry-After' retry-after '60'
settle

[ "$(ingest_seen)" = 1 ] && pass 'one request reached the ingest' || fail "the ingest saw $(ingest_seen) requests, expected 1"
expected='sni=ingest.test method=POST uri=/api/4242/envelope/ host=ingest.test type=application/x-sentry-envelope cookie= auth= referer= origin= ua= xff= xri= xfh= xfp= sentry= custom= body={"dsn":"TUNNELBODY"}'
if [ "$(tail -n 1 "$INGEST_LOG" 2>/dev/null)" = "$expected" ]; then
	pass 'the ingest got the body at the configured path, and nothing of the client but the body'
else
	fail "the ingest got: $(tail -n 1 "$INGEST_LOG" 2>/dev/null)"
fi

before=$(ingest_seen)
for method in GET PUT DELETE OPTIONS PATCH; do
	probe "$method" "$TUNNEL"
	assert_status "$method $TUNNEL" 405
	assert_header_is "$method $TUNNEL names what is allowed" allow 'POST'
done
report "$TUNNEL/extra"
assert_status "POST $TUNNEL/extra is not the tunnel" 405
report "$TUNNEL?sentry_key=x"
assert_status 'a report with a query string' 400
report "$TUNNEL" -H "Referer: https://$HOST/confirm-email?token=x"
assert_status 'a report with a query string in the referrer' 400
probe POST "$TUNNEL" --data-binary "@$T/body-200k"
assert_status '200 KB to the tunnel' 413
report "$TUNNEL" --interface 127.0.0.2
assert_status 'a client outside the LAN range cannot use the tunnel' 403
settle
[ "$(ingest_seen)" = "$before" ] && pass 'none of the refused requests reached the ingest' || fail 'a refused request reached the ingest'

head -c 60000 /dev/zero | tr '\0' 'a' >"$T/body-60k"
head -c 70000 /dev/zero | tr '\0' 'a' >"$T/body-70k"
probe POST "$TUNNEL" --data-binary "@$T/body-60k"
assert_status '60 KB to the tunnel' 200
probe POST "$TUNNEL" --data-binary "@$T/body-70k"
assert_status '70 KB to the tunnel' 413
if grep -q 'buffered to a temporary file' "$LOG/error.log" "$LOG/qpanel.error.log" 2>/dev/null; then fail 'a report was written to the disk'; else pass 'no report was written to the disk'; fi

restart_nginx
assert_burst 'tunnel (30 a minute, burst 10)' "$TUNNEL" 15 11 12
post /public-authorization
assert_status 'the login is not limited by the tunnel' 200

# The certificate is checked: one that no trusted authority signed ends the request at nginx.
fill untrusted.test
restart_nginx
settle
before=$(ingest_seen)
report "$TUNNEL"
assert_status 'an ingest with an untrusted certificate' 502
assert_security_headers 'a 502 from the tunnel'
settle
[ "$(ingest_seen)" = "$before" ] && pass 'nothing is sent to an untrusted ingest' || fail 'a report reached an untrusted ingest'

fill ingest.test

# --------------------------------------------------------------------------------------
# 7. The logs
# --------------------------------------------------------------------------------------
echo
echo '--- Logs'
restart_nginx

# Markers in the places a credential travels. None of them may be in any file under $LOG.
M_BEARER=SECRETBEARER9f3a41
M_COOKIE=SECRETCOOKIE7c1d02
M_BODY=SECRETBODY5e2b77
M_QUERY=SECRETQUERY1a2b3c
M_LINK=SECRETLINK8d7e6f
M_REFERER=SECRETREFERER3c4d5e

probe POST /admin-authenticated-resource -H 'Content-Type: application/json' \
	-H "Authorization: Bearer access:$M_BEARER" -H "Cookie: refresh_token=$M_COOKIE" \
	--data-binary "{\"query\":\"mutation { login(password: \\\"$M_BODY\\\") }\"}"
assert_status 'the marker request is served' 200
probe POST "/admin-authenticated-resource?token=$M_QUERY" -H 'Content-Type: application/json' --data '{}'
assert_status 'the marker query is refused' 400
probe GET "/confirm-email?token=$M_LINK" -H "Referer: https://$HOST/x?token=$M_REFERER"
assert_status 'the marker link is served' 200

# Whatever fails, with the token in the query or in the referrer. The failures are made on the
# throwaway copy: a service that is not there, a page that holds its connection while an address may
# hold one, a deploy with no index.html. Each is made first without a token, so that the check
# cannot pass because nothing failed.
cp "$CONF/conf.d/10-upstreams.conf" "$T/upstreams.kept"
cp "$CONF/sites-enabled/qpanel.conf" "$T/vhost.kept"
sed -i 's#server 127\.0\.0\.1:24144;#server 127.0.0.1:24199;#' "$CONF/conf.d/10-upstreams.conf"
sed -i 's#limit_conn qpanel_conn 32;#limit_conn qpanel_conn 1;#' "$CONF/sites-enabled/qpanel.conf"
restart_nginx

# An upstream that is not there.
post /logout
assert_status 'a service that is down' 502
post "/logout?token=$M_QUERY"
assert_status 'a service that is down, asked with a query' 400
post /logout -H "Referer: https://$HOST/confirm-email?token=$M_REFERER"
assert_status 'a service that is down, asked with a referrer' 400

# A rate limit that is spent.
burst_codes /public-authorization 15 >/dev/null
post /public-authorization
assert_status 'the login, rate limited' 429
post "/public-authorization?token=$M_QUERY"
assert_status 'the login, rate limited and asked with a query' 400
post /public-authorization -H "Referer: https://$HOST/confirm-email?token=$M_REFERER"
assert_status 'the login, rate limited and asked with a referrer' 400

# The connection limit on the confirmation page: one download holds the address's only slot.
mv "$WWW/index.html" "$T/index.kept"
head -c 33554432 /dev/zero >"$WWW/index.html"
curl -sk --http1.1 --max-time 30 --limit-rate 20k -o /dev/null -D "$T/slow.hdr" \
	--resolve "$HOST:$HTTPS_PORT:127.0.0.1" "https://$HOST:$HTTPS_PORT/confirm-email?token=$M_LINK" 2>/dev/null &
slow=$!
for i in $(seq 1 50); do
	grep -q '^HTTP' "$T/slow.hdr" 2>/dev/null && break
	sleep 0.1
done
probe GET "/confirm-email?token=$M_LINK"
assert_status 'the confirmation page, over the connection limit' 429
post /admin-authenticated-resource
assert_status 'an endpoint, over the connection limit' 429
kill "$slow" 2>/dev/null
wait "$slow" 2>/dev/null

# A deploy that left no index.html.
rm "$WWW/index.html"
restart_nginx
probe GET "/confirm-email?token=$M_LINK"
assert_status 'the confirmation page with no index.html' 500
mv "$T/index.kept" "$WWW/index.html"

# A body that is too large, a file that is refused and one that is missing.
probe POST "/confirm-email?token=$M_LINK" --data-binary "@$T/body-20k"
assert_status 'a body too large for the page' 413
probe GET "/.env?token=$M_QUERY"
assert_status 'a refused dotfile' 403
probe GET "/assets/app.js.map?token=$M_QUERY"
assert_status 'a refused source map' 403
probe GET /assets/missing.js -H "Referer: https://$HOST/confirm-email?token=$M_REFERER"
assert_status 'a missing asset' 404
head -c 2000000 /dev/zero >"$T/body-2m"
code=$(curl -s -o /dev/null -w '%{http_code}' -H 'Expect:' --data-binary "@$T/body-2m" \
	--resolve "$HOST:$HTTP_PORT:127.0.0.1" "http://$HOST:$HTTP_PORT/confirm-email?token=$M_LINK")
[ "$code" = 413 ] && pass 'a body too large for the redirect on :80' || fail "a body too large on :80 got $code"

cp "$T/upstreams.kept" "$CONF/conf.d/10-upstreams.conf"
cp "$T/vhost.kept" "$CONF/sites-enabled/qpanel.conf"

# The control: the failures of the endpoints are still logged.
for entry in 'connect() failed' 'limiting requests' 'limiting connections'; do
	if grep -qF -- "$entry" "$LOG/qpanel.error.log"; then pass "the error log has '$entry' for the endpoints"; else fail "the error log lacks '$entry'"; fi
done

if grep -qE '(request|referrer): "[^"]*\?' "$LOG/error.log" "$LOG/qpanel.error.log" 2>/dev/null; then
	fail "an error log entry holds a query string: $(grep -hE '(request|referrer): "[^"]*\?' "$LOG/error.log" "$LOG/qpanel.error.log" | head -n 1)"
else
	pass 'no error log entry holds a query string'
fi

found=$(grep -rlE "$M_BEARER|$M_COOKIE|$M_BODY|$M_QUERY|$M_LINK|$M_REFERER" "$LOG" || true)
[ -z "$found" ] && pass 'no log file holds a bearer token, a cookie, a body, a query string or a referrer' || fail "a log file holds a planted marker: $found"

if grep -qE 'POST /admin-authenticated-resource\?\[query\] HTTP/1\.1" 400' "$LOG/qpanel.access.log" &&
	grep -qE 'GET /confirm-email\?\[query\] HTTP/1\.1" 200' "$LOG/qpanel.access.log"; then
	pass 'the access log names the request, the query replaced by a marker (so the check above is not vacuous)'
else
	fail 'the access log lacks the marker requests'
	tail -n 5 "$LOG/qpanel.access.log" | sed 's/^/        /'
fi

if grep -qE '^[0-9T:+-]+ 127\.0\.0\.1 qpanel\.example\.internal "POST ' "$LOG/qpanel.access.log"; then
	pass 'the access log line is time, client address, host, request, status'
else
	fail 'the access log line has an unexpected shape'
fi

if grep -qE '\[(emerg|alert|crit)\]' "$LOG/error.log" "$LOG"/qpanel.error.log 2>/dev/null; then
	fail 'the error log holds an emerg, alert or crit entry'
	# The entries themselves: the logs go with the run, and without them a failure cannot be read.
	grep -hE '\[(emerg|alert|crit)\]' "$LOG/error.log" "$LOG"/qpanel.error.log 2>/dev/null | head -n 10
else
	pass 'the error log holds no emerg, alert or crit entry'
fi

# --------------------------------------------------------------------------------------
echo
echo "$PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
