#!/usr/bin/env bash
# Builds a qPanel install from nothing, in containers: nginx with TLS and the built web app, PostgreSQL 18, a three-node
# Redis cluster, the database, roles, migrations, ACL user and keys through qpanel-db-setup, and the four services.
#
# Every container shares the network namespace of the nginx one, which has no network at all: the services are on
# loopback as on a real host, no port is published on the runner, and nothing can call an outside service. Every key
# and password is made here, for this run alone.
#
# Needs, already done: `yarn install` in qpanel-db-setup and the four services, the public authorization build and the
# web app build. See common.sh for E2E_ID and E2E_WORK.

set -euo pipefail
# shellcheck source=common.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/common.sh"

umask 077
mkdir -p "$E2E_WORK/env" "$E2E_WORK/certs" "$E2E_WORK/out"

# ---------------------------------------------------------------------------------------------------------------------
# Secrets. Each is masked in the job log and listed in secrets.txt, which scrub.py takes out of everything uploaded.
# ---------------------------------------------------------------------------------------------------------------------
: > "$E2E_WORK/secrets.txt"
secret() {
  echo "::add-mask::$1"
  printf '%s\n' "$1" >> "$E2E_WORK/secrets.txt"
}

pg_superuser=$(openssl rand -hex 24)
pg_migrator=$(openssl rand -hex 24)
pg_app=$(openssl rand -hex 24)
redis_admin=$(openssl rand -hex 24)
redis_app=$(openssl rand -hex 24)
keygrip_kek=$(openssl rand -base64 32)
signing_key=$(openssl rand -base64 32)
# Three character classes, and not the name part of the admin's address: the app's password rules.
admin_password="Aa9-$(openssl rand -hex 16)"
other_password="Bb8-$(openssl rand -hex 16)"
# Of no SocketLabs account: the mails never leave the stack (mail-sink.mjs).
mail_key=$(openssl rand -hex 24)
for value in "$pg_superuser" "$pg_migrator" "$pg_app" "$redis_admin" "$redis_app" "$keygrip_kek" "$signing_key" "$admin_password" \
  "$other_password" "$mail_key"; do
  secret "$value"
done

# ---------------------------------------------------------------------------------------------------------------------
# The edge: the parent's nginx configuration as it is, with a certificate of this run.
# ---------------------------------------------------------------------------------------------------------------------
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 1 \
  -subj '/CN=qpanel.example.internal' -addext 'subjectAltName=DNS:qpanel.example.internal' \
  -keyout "$E2E_WORK/certs/qpanel.key" -out "$E2E_WORK/certs/qpanel.crt" > /dev/null 2>&1

# nginx's worker is another user: the build must be readable by it, whatever the runner's umask.
chmod -R a+rX "$ROOT/qpanel-admin/dist"

docker run -d --name "$E2E_ID-edge" "${LABELS[@]}" --network none --add-host qpanel.example.internal:127.0.0.1 \
  -v "$ROOT/nginx/nginx.conf:/etc/nginx/nginx.conf:ro" \
  -v "$ROOT/nginx/conf.d:/etc/nginx/conf.d:ro" \
  -v "$ROOT/nginx/snippets:/etc/nginx/snippets:ro" \
  -v "$ROOT/nginx/sites-available:/etc/nginx/sites-enabled:ro" \
  -v "$E2E_WORK/certs:/etc/nginx/certs:ro" \
  -v "$ROOT/qpanel-admin/dist:/srv/qpanel-admin/dist:ro" \
  "$NGINX_IMAGE" > /dev/null

# Waits until a command succeeds, and gives up after a few minutes: many installs may be starting on the same host.
wait_for() {
  local what=$1
  shift
  for _ in $(seq 1 240); do
    if "$@" > /dev/null 2>&1; then return 0; fi
    sleep 1
  done
  echo "$what never answered" >&2
  return 1
}

port_open() {
  docker exec "$E2E_ID-edge" bash -c "exec 3<> /dev/tcp/127.0.0.1/$1"
}

wait_for nginx port_open 443

# ---------------------------------------------------------------------------------------------------------------------
# PostgreSQL: sql/bootstrap.sql, as a real install runs it, for the environment `prod`.
# ---------------------------------------------------------------------------------------------------------------------
cat > "$E2E_WORK/env/postgres.env" <<ENV
POSTGRES_PASSWORD=$pg_superuser
E2E_MIGRATOR_PASSWORD=$pg_migrator
E2E_APP_PASSWORD=$pg_app
ENV

docker run -d --name "$E2E_ID-pg" "${LABELS[@]}" --network "container:$E2E_ID-edge" \
  --env-file "$E2E_WORK/env/postgres.env" "$POSTGRES_IMAGE" > /dev/null

# Over TCP: the server the image starts while it initialises listens on the socket only.
wait_for PostgreSQL docker exec "$E2E_ID-pg" pg_isready -h 127.0.0.1 -U postgres -q

# shellcheck disable=SC2016 # the variables are the container's
docker exec -i "$E2E_ID-pg" sh -c 'exec psql -U postgres -v ON_ERROR_STOP=1 -q -v env=prod \
  -v migrator_password="$E2E_MIGRATOR_PASSWORD" -v app_password="$E2E_APP_PASSWORD" -f -' \
  < "$ROOT/BEs/qpanel-db-setup/sql/bootstrap.sql"

# ---------------------------------------------------------------------------------------------------------------------
# Redis: a three-master cluster, then redis/bootstrap-acl.sh for the ACL user `qpanel_prod`.
# ---------------------------------------------------------------------------------------------------------------------
printf 'REDIS_ADMIN_PASSWORD=%s\n' "$redis_admin" > "$E2E_WORK/env/redis.env"

# shellcheck disable=SC2016 # the variables are the container's
docker run -d --name "$E2E_ID-redis" "${LABELS[@]}" --network "container:$E2E_ID-edge" \
  --env-file "$E2E_WORK/env/redis.env" -v "$ROOT/BEs/qpanel-db-setup/redis:/qpanel-redis:ro" "$REDIS_IMAGE" sh -c '
    for port in 7001 7002 7003; do
      printf "%s\n" "port $port" "bind 127.0.0.1" "cluster-enabled yes" "cluster-announce-ip 127.0.0.1" \
        "cluster-config-file /data/nodes-$port.conf" "appendonly no" "save \"\"" \
        "requirepass $REDIS_ADMIN_PASSWORD" "masterauth $REDIS_ADMIN_PASSWORD" > "/tmp/redis-$port.conf"
      redis-server "/tmp/redis-$port.conf" &
    done
    wait' > /dev/null

redis_cli() {
  # shellcheck disable=SC2016 # the variables are the container's
  docker exec "$E2E_ID-redis" sh -c 'REDISCLI_AUTH="$REDIS_ADMIN_PASSWORD" exec redis-cli "$@"' sh "$@"
}
node_answers() { redis_cli -p "$1" ping | grep -qx PONG; }
cluster_ok() { redis_cli -p "$1" cluster info | grep -q 'cluster_state:ok'; }

for port in 7001 7002 7003; do wait_for "Redis node $port" node_answers "$port"; done
redis_cli --cluster create 127.0.0.1:7001 127.0.0.1:7002 127.0.0.1:7003 --cluster-replicas 0 --cluster-yes > /dev/null
for port in 7001 7002 7003; do wait_for "the Redis cluster on $port" cluster_ok "$port"; done

printf '%s\n%s\n%s\n' "$redis_admin" "$redis_app" "$redis_app" |
  docker exec -i "$E2E_ID-redis" bash /qpanel-redis/bootstrap-acl.sh prod default 127.0.0.1:7001 127.0.0.1:7002 127.0.0.1:7003

# ---------------------------------------------------------------------------------------------------------------------
# qpanel-db-setup: the migrations, the Keygrip key set, the master key, the public half of the signing key.
# ---------------------------------------------------------------------------------------------------------------------
redis_env="REDIS_IS_CLUSTER=1
REDIS_DB1_HOST=127.0.0.1
REDIS_DB1_PORT=7001
REDIS_DB2_HOST=127.0.0.1
REDIS_DB2_PORT=7002
REDIS_DB3_HOST=127.0.0.1
REDIS_DB3_PORT=7003
REDIS_USERNAME=qpanel_prod
REDIS_PASSWORD=$redis_app
REDIS_KEY=qpanel_prod:"

migrator_url="DATABASE_MIGRATOR_URL=postgresql://qpanel_prod_migrator:$pg_migrator@127.0.0.1:5432/qpanel_prod?sslmode=disable"

cat > "$E2E_WORK/env/db-setup.env" <<ENV
$redis_env
$migrator_url
KEYGRIP_KEK=$keygrip_kek
SESSION_SIGNING_KEY=$signing_key
ENV

docker volume create "${LABELS[@]}" "$SECRETS_VOLUME" > /dev/null

db_setup() {
  docker run --rm "${LABELS[@]}" --network "container:$E2E_ID-edge" --env-file "$E2E_WORK/env/db-setup.env" \
    -v "$ROOT:/app:ro" -v "$SECRETS_VOLUME:/run/qpanel" -w /app/BEs/qpanel-db-setup "$NODE_IMAGE" node src/bin.mts "$@"
}

db_setup up
db_setup keygrip seed
db_setup master-key mint --path /run/qpanel/master-key.json
verify_key=$(db_setup session-key public)

# ---------------------------------------------------------------------------------------------------------------------
# The four services, each started as its systemd unit starts it (ops/deploy/systemd).
# ---------------------------------------------------------------------------------------------------------------------
# service <name> <port> <repository> <env lines> <node arguments...>
service() {
  local name=$1 port=$2 repository=$3 lines=$4
  shift 4
  printf '%s\n' "$redis_env" 'NODE_ENV=production' 'TRUST_PROXY=1' "PORT=$port" "$lines" > "$E2E_WORK/env/$name.env"
  docker run -d --name "$E2E_ID-$name" "${LABELS[@]}" --network "container:$E2E_ID-edge" \
    --env-file "$E2E_WORK/env/$name.env" -v "$ROOT:/app:ro" -v "$SECRETS_VOLUME:/run/qpanel:ro" \
    -w "/app/BEs/$repository" "$NODE_IMAGE" node --disable-sigusr1 "$@" > /dev/null
}

database_url="DATABASE_URL=postgresql://qpanel_prod_app:$pg_app@127.0.0.1:5432/qpanel_prod?sslmode=disable"
writer="$database_url
KEYGRIP_KEK=$keygrip_kek
SESSION_SIGNING_KEY=$signing_key
SESSION_VERIFY_KEY=$verify_key"

service public 4141 qpanel-public-authorization "$writer" dist/index.mjs
service refresh 4142 qpanel-admin-authenticated-authorization "$writer" --import ./src/instrument.mts src/main.mts
# The mail settings, written once as on a real host: the domain service and the daily reminder read the same ones.
mail="SOCKETLABS_SERVER_ID=1
SOCKETLABS_SERVER_APIKEY=$mail_key
EMAIL_FROM=qpanel@example.com
PLATFORM_NAME=qPanel
APP_DOMAIN=https://qpanel.example.internal"

# The stack's mail server, which is also what runs the daily reminder when a spec asks (mail-sink.mjs). Its environment is
# that of qpanel-domain-reminders@.service: PostgreSQL and mail.
printf '%s\n' 'NODE_ENV=production' "$database_url" "$mail" > "$E2E_WORK/env/mail.env"
docker run -d --name "$E2E_ID-mail" "${LABELS[@]}" --network "container:$E2E_ID-edge" \
  --env-file "$E2E_WORK/env/mail.env" -v "$ROOT:/app:ro" "$NODE_IMAGE" node /app/e2e/stack/mail-sink.mjs > /dev/null
wait_for 'the mail sink' port_open 8025

# The one service that calls outside: mail goes to that server, the place search is answered inside it (fake-outside.mjs).
service resource 4143 qpanel-admin-authenticated-resource "$database_url
SESSION_VERIFY_KEY=$verify_key
QPANEL_MASTER_KEY_PATH=/run/qpanel/master-key.json
$mail" --import /app/e2e/stack/fake-outside.mjs src/index.mts
service logout 4144 qpanel-authenticated-logout "KEYGRIP_KEK=$keygrip_kek
SESSION_VERIFY_KEY=$verify_key" src/index.mts

# A service that stopped is said at once, with the end of its log. None of them logs a secret before its port is open.
running() {
  [ "$(docker inspect -f '{{.State.Running}}' "$E2E_ID-$1")" = true ]
}
for pair in public:4141 refresh:4142 resource:4143 logout:4144; do
  name=${pair%:*}
  port=${pair#*:}
  for attempt in $(seq 1 240); do
    if running "$name" && port_open "$port" 2> /dev/null; then break; fi
    if ! running "$name" || [ "$attempt" = 240 ]; then
      echo "the $name service is not listening" >&2
      docker logs --tail 50 "$E2E_ID-$name" >&2
      exit 1
    fi
    sleep 1
  done
done

# ---------------------------------------------------------------------------------------------------------------------
# The setup token of the fresh install, as the person who installs it reads it: from the service's log. It is printed
# just after the port opens.
# ---------------------------------------------------------------------------------------------------------------------
token=''
for _ in $(seq 1 240); do
  token=$(docker logs "$E2E_ID-public" 2>&1 |
    sed -n '/Setup token (valid/,/Enter it in the setup form/s/^    \([^ ]\{1,\}\)$/\1/p')
  if [ -n "$token" ]; then break; fi
  sleep 1
done
if [ -z "$token" ]; then
  # Its log is not printed here: with a token in another shape it would show it unmasked.
  echo 'no setup token in the public authorization log: compare the lines read above with the banner of' >&2
  echo 'BEs/qpanel-public-authorization/src/lib/setup/setupToken.mts' >&2
  exit 1
fi
secret "$token"

cat > "$E2E_WORK/env/playwright.env" <<ENV
CI=1
E2E_ADMIN_PASSWORD=$admin_password
E2E_OTHER_PASSWORD=$other_password
E2E_SETUP_TOKEN=$token
ENV

echo 'the stack is up'
