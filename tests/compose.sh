#!/usr/bin/env bash
# Runs Gadia with Compose, with each kind of HTTPS. A client on a separate
# network plays the visitor. Usage: tests/compose.sh [image]
# RESTART_DOCKER=1 also restarts the Docker service (CI only).
set -euo pipefail

export GADIA_IMAGE=${1:-gadia:dev}
root=$(cd "$(dirname "$0")/.." && pwd)
project="gadia-compose-$$"
domain=ecole.example.com
work=$(mktemp -d)
files=()

# Compose only receives the variables it needs: it would interpret, and print,
# the "$" of the other settings
dc() {
  (
    while IFS= read -r line; do export "${line?}"; done < <(grep -E '^(GADIA_|DB_PASSWORD=)' "$work/gadia.env")
    docker compose --progress quiet -p "$project" --project-directory "$work" --env-file /dev/null "${files[@]}" "$@"
  )
}

finish() {
  if [ ${#files[@]} -gt 0 ]; then dc down -v --remove-orphans >/dev/null 2>&1 || true; fi
  # Not removed by "down" when the last mode has no Caddy
  docker volume ls -q --filter "label=com.docker.compose.project=$project" | xargs docker volume rm >/dev/null 2>&1 || true
  # Nor this one: Docker then runs out of addresses after some thirty tests
  docker network ls -q --filter "label=com.docker.compose.project=$project" | xargs docker network rm >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap finish EXIT
trap 'exit 130' INT TERM

fail() {
  echo "FAILED: $1"
  dc ps -a --format '{{.Service}} {{.Status}}' || true
  dc logs --tail 15 --no-log-prefix || true
  exit 1
}

cp -R "$root/compose/." "$work/"
mkdir -p "$work/certs"

# settings <auto|files|proxy>
settings() {
  docker run --rm --network none "$GADIA_IMAGE" keys >"$work/gadia.env"
  cat >>"$work/gadia.env" <<END
GADIA_IMAGE=$GADIA_IMAGE
GADIA_DOMAIN=$domain
GADIA_HTTPS=$1
GADIA_HTTP_PORT=18080
GADIA_HTTPS_PORT=18443
GADIA_LOCAL_PORT=13333
S3_SECRET_ACCESS_KEY=with\$dollar
END
}

# A visitor on a separate network, and an ACME server for the "auto" mode
cat >"$work/test.yml" <<'END'
services:
  caddy:
    environment:
      GADIA_ACME_CA: https://pebble:14000/dir
      SSL_CERT_FILE: /certs/pebble.pem
    networks:
      front:
      outside:
        aliases: [ecole.example.com]
  visitor:
    image: ${GADIA_IMAGE}
    entrypoint: [sleep, infinity]
    init: true
    environment: { NODE_TLS_REJECT_UNAUTHORIZED: "0", NODE_NO_WARNINGS: "1" }
    networks: [outside]
  pebble:
    image: ghcr.io/letsencrypt/pebble@sha256:0c81f05db371f436c97fb894bd6d2ab8fc9c8e2ce40f8bef8a8e15941bcd75ef
    environment: { PEBBLE_VA_ALWAYS_VALID: "1", PEBBLE_VA_NOSLEEP: "1" }
    networks: [outside]
networks:
  outside:
END

# visit <url> [header value]: prints the status, the location and the body
visit() {
  dc exec -T visitor node -e '
    const [url, forwarded, body] = process.argv.slice(1)
    const headers = { "content-type": "application/json" }
    if (forwarded) headers["x-forwarded-for"] = forwarded
    const method = body ? "POST" : "GET"
    fetch(url, { redirect: "manual", method, body, headers, signal: AbortSignal.timeout(5000) }).then(async (r) =>
      console.log(r.status, r.headers.get("location") ?? "-", r.headers.get("strict-transport-security") ?? "-", await r.text())
    )' "$@" 2>/dev/null || true
}

issuer() {
  dc exec -T visitor node -e '
    const socket = require("node:tls").connect({ host: process.argv[1], servername: process.argv[1], port: 443, rejectUnauthorized: false }, () => {
      console.log(socket.getPeerCertificate().issuer.CN)
      socket.end()
    })' "$domain"
}

wait_ready() {
  for _ in $(seq 1 90); do
    case "$(visit "https://$domain/api/health/ready")" in "200 "*) return ;; esac
    sleep 0.5
  done
  fail "Gadia should be ready"
}

sql() { dc exec -T db psql -U gadia -d gadia -Atc "$1"; }

published() {
  # shellcheck disable=SC2016 # template of Docker, not of the shell
  dc ps -q | xargs docker inspect --format \
    '{{range $port, $all := .HostConfig.PortBindings}}{{range $all}}{{.HostIp}}:{{.HostPort}}>{{$port}} {{end}}{{end}}' |
    tr -d '\n' | tr ' ' '\n' | sort | tr '\n' ' '
}

pebble=$(docker create "ghcr.io/letsencrypt/pebble@sha256:0c81f05db371f436c97fb894bd6d2ab8fc9c8e2ce40f8bef8a8e15941bcd75ef")
docker cp -q "$pebble:/test/certs/pebble.minica.pem" "$work/certs/pebble.pem"
docker rm "$pebble" >/dev/null
chmod 644 "$work/certs/pebble.pem"

echo "0. New volumes can be created many times without a collision"
settings proxy
files=(-f "$work/compose.yml" -f "$work/compose.proxy.yml")
for _ in $(seq 1 25); do
  dc create >"$work/log" 2>&1 || { cat "$work/log"; fail "the containers should be created"; }
  dc down -v >/dev/null 2>&1
done

echo "1. Everything starts, with an automatic certificate"
settings auto
files=(-f "$work/compose.yml" -f "$work/compose.https.yml" -f "$work/test.yml")
dc up -d --wait >"$work/log" 2>&1 || { cat "$work/log"; fail "the services should start"; }
[ ! -s "$work/log" ] || { cat "$work/log"; fail "nothing should be printed"; }
wait_ready
grep -q "Pebble" <<<"$(issuer)" || fail "the certificate should come from the ACME server"
grep -q "max-age=31536000" <<<"$(visit "https://$domain/")" || fail "HTTPS should be remembered"

echo "2. Plain HTTP leads to HTTPS"
grep -q "^30[18] https://$domain/eleve" <<<"$(visit "http://$domain/eleve")" || fail "HTTP should be redirected"

echo "3. The address of the visitor is known, and cannot be forged"
wrong='{"login":"nobody.here","password":"wrong"}'
grep -q "^401" <<<"$(visit "https://$domain/api/auth/login" 203.0.113.9 "$wrong")" || fail "the sign-in should be refused"
address=$(sql "select address from security_events")
network=$(docker inspect "$(dc ps -q visitor)" --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}')
[ "$address" = "${network%.*}.0" ] || fail "the address should be ${network%.*}.0, not $address"

echo "4. Only the web ports are published"
[ "$(published)" = ":18080>80/tcp :18443>443/tcp :18443>443/udp " ] || fail "unexpected ports: $(published)"
grep -q "bad address" <<<"$(dc exec -T caddy wget -q -T 2 -O- http://db:5432 2>&1)" || fail "Caddy should not see the database"

echo "5. Settings reach the application unchanged"
[ "$(dc exec -T web printenv S3_SECRET_ACCESS_KEY)" = "with\$dollar" ] || fail "a value was changed"

echo "6. The database comes back without help"
dc stop db >/dev/null 2>&1
grep -q "^503" <<<"$(visit "https://$domain/api/health/ready")" || fail "the missing database should be reported"
dc start db >/dev/null 2>&1
wait_ready

echo "6b. A page takes the place of Gadia while it is stopped"
dc stop web >/dev/null 2>&1
page=$(visit "https://$domain/eleve/notes")
[[ $page == "503 "*"revient dans un instant"* ]] || fail "a page should be shown: $page"
if grep -qE '(src|href)="?http' <<<"$page"; then fail "the page should not load anything"; fi
grep -q '^503 .*"code":"E_UNAVAILABLE"' <<<"$(visit "https://$domain/api/school")" || fail "the API should answer in JSON"
dc start web >/dev/null 2>&1
wait_ready

echo "6c. Even in search of a failure, the logs hold no code of the ENT"
sed -i.bak 's/^\tadmin off$/&\n\tdebug/' "$work/caddy/auto.caddy"
grep -qx "[[:space:]]debug" "$work/caddy/auto.caddy" || fail "the search should be on"
dc restart caddy >/dev/null 2>&1
wait_ready
back="https://$domain/api/auth/providers/an-ent/return?code=SECRET-CODE&state=SECRET-STATE&iss=kept"
visit "$back" >/dev/null
dc stop web >/dev/null 2>&1
visit "$back" >/dev/null
dc start web >/dev/null 2>&1
wait_ready
dc logs --no-log-prefix caddy >"$work/log" 2>&1
grep -q "an-ent/return?iss=kept" "$work/log" || fail "the request should be in the logs"
if grep -q "SECRET-" "$work/log"; then grep -m3 "SECRET-" "$work/log"; fail "the logs should not hold a code of the ENT"; fi

if [ "${RESTART_DOCKER:-}" = 1 ]; then
  echo "7. Everything comes back after a restart of the server"
  dc exec -T web sh -c 'echo kept >/data/files/kept'
  dc kill -s SIGKILL >/dev/null 2>&1
  dc start >/dev/null 2>&1
  sudo systemctl restart docker
  # The visitor has no restart policy
  dc start visitor >/dev/null 2>&1
  wait_ready
  [ "$(dc exec -T web cat /data/files/kept)" = kept ] || fail "the files should remain"
  [ "$(sql 'select count(*) > 0 from security_events')" = t ] || fail "the data should remain"
fi

echo "8. A certificate given by the school is used"
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=School CA" \
  -addext "subjectAltName=DNS:$domain" -keyout "$work/certs/key.pem" -out "$work/certs/cert.pem" 2>/dev/null
sed -i.bak 's/^GADIA_HTTPS=.*/GADIA_HTTPS=files/' "$work/gadia.env"
dc up -d --wait >"$work/log" 2>&1 || { cat "$work/log"; fail "the services should start"; }
wait_ready
[ "$(issuer)" = "School CA" ] || fail "the given certificate should be used"

echo "9. Behind an existing proxy, only a local port is open"
sed -i.bak 's/^GADIA_HTTPS=.*/GADIA_HTTPS=proxy/' "$work/gadia.env"
files=(-f "$work/compose.yml" -f "$work/compose.proxy.yml")
dc up -d --wait --remove-orphans >"$work/log" 2>&1 || { cat "$work/log"; fail "the services should start"; }
[ "$(published)" = "127.0.0.1:13333>3333/tcp " ] || fail "unexpected ports: $(published)"
curl -fsS -o /dev/null http://127.0.0.1:13333/api/health/ready || fail "the local port should answer"
# The existing proxy adds the real address after the one made up by a pupil
curl -sS -o /dev/null -H "X-Forwarded-For: 9.9.9.9, 192.168.1.10" -H "Content-Type: application/json" \
  -d "$wrong" http://127.0.0.1:13333/api/auth/login
address=$(sql "select address from security_events order by created_at desc limit 1")
[ "$address" = 192.168.1.0 ] || fail "the made-up address should be ignored, not $address"

echo "OK"
