#!/usr/bin/env bash
# Runs the image as in production: read-only, without privileges, on an
# empty PostgreSQL. Usage: tests/image.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
version=$(sed -n 's/.*"version": "\(.*\)".*/\1/p' "$(dirname "$0")/../versions.json")
id="gadia-test-$$"
work=$(mktemp -d)

finish() {
  docker ps -aq --filter "label=$id" | xargs docker rm -fv >/dev/null 2>&1 || true
  docker volume rm "$id" >/dev/null 2>&1 || true
  docker network rm "$id" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap finish EXIT
trap 'exit 130' INT TERM

fail() {
  echo "FAILED: $1"
  [ ! -s "$work/out" ] || tail -20 "$work/out"
  for name in $(docker ps -a --filter "label=$id" --format "{{.Names}}" | grep -v -- "-db$"); do
    docker logs "$name" 2>&1 | tail -15 | sed "s/^/  [${name##*-}] /"
  done
  exit 1
}

cat >"$work/env" <<END
APP_URL=http://localhost:3333
DB_HOST=db
DB_USER=gadia
DB_DATABASE=gadia
END

# gadia [docker options...] -- [command...]
gadia() {
  local options=()
  while [ "$1" != "--" ]; do
    options+=("$1")
    shift
  done
  shift
  docker run --label "$id" --network "$id" --env-file "$work/env" \
    --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges \
    "${options[@]}" "$image" "$@"
}

# get <container> <path>: prints the status, then the body
get() {
  docker exec "$1" node -e "
    fetch('http://127.0.0.1:3333$2').then(async (r) => console.log(r.status, await r.text()))
  " 2>/dev/null || true
}

# wait_status <container> <status>
wait_status() {
  for _ in $(seq 1 60); do
    case "$(get "$1" /api/health/ready)" in "$2 "*) return ;; esac
    sleep 0.5
  done
  fail "$1 should answer $2"
}

echo "0. The image creates the secrets"
keys() { docker run --rm --network none --read-only --cap-drop ALL "$image" keys; }
keys >"$work/keys" || fail "the keys should be created"
[ "$(cut -d= -f1 "$work/keys" | tr '\n' ' ')" = \
  "APP_KEY MFA_KEY_BASE64 JWT_PRIVATE_KEY_BASE64 JWT_PUBLIC_KEY_BASE64 DB_PASSWORD " ] ||
  fail "the five names should be printed"
if grep -q "[\$\"' ]" "$work/keys"; then fail "a value would need quotes"; fi
keys >"$work/other"
[ "$(sort -u "$work/keys" "$work/other" | wc -l)" -eq 10 ] || fail "the keys should differ each time"
# The public key must be the one of the private key
docker run --rm --env-file "$work/keys" --entrypoint node "$image" -e '
  const { createPrivateKey, createPublicKey } = require("node:crypto")
  const pem = (name) => Buffer.from(process.env[name], "base64").toString()
  const spki = { type: "spki", format: "pem" }
  const derived = createPublicKey(createPrivateKey(pem("JWT_PRIVATE_KEY_BASE64"))).export(spki)
  process.exit(derived === pem("JWT_PUBLIC_KEY_BASE64") ? 0 : 1)
' || fail "the JWT keys should be a pair"
cat "$work/keys" >>"$work/env"

docker run --rm --network none --entrypoint tar "$image" -C /usr/local/share/gadia -cf - . | (mkdir "$work/program" && tar -C "$work/program" -xf -)
for name in cli compose systemd; do
  diff -r "$(dirname "$0")/../$name" "$work/program/$name" || fail "the image should hold the files of $name"
done

for name in org.opencontainers.image.revision net.gadia.api.revision net.gadia.frontend.revision; do
  value=$(docker image inspect "$image" --format "{{index .Config.Labels \"$name\"}}")
  [[ $value =~ ^([0-9a-f]{40}(-dirty)?|local)$ ]] || fail "$name should be a commit, not \"$value\""
done
docker run --rm --network none --entrypoint sh "$image" -c '
  for tool in npm npx corepack yarn yarnpkg; do ! command -v $tool || exit 1; done
  [ ! -e /usr/local/lib/node_modules ] && [ ! -e /app/tests ] &&
    [ -z "$(find /app -name "*.map" -not -path "*/node_modules/*")" ]' >"$work/out" || fail "the image should only hold what it needs"

docker network create "$id" >/dev/null
docker volume create "$id" >/dev/null
docker run -d --label "$id" --network "$id" --network-alias db --name "$id-db" \
  -e POSTGRES_USER=gadia -e "POSTGRES_PASSWORD=$(sed -n 's/^DB_PASSWORD=//p' "$work/keys")" -e POSTGRES_DB=gadia \
  postgres:18-trixie >/dev/null
for _ in $(seq 1 60); do
  docker exec "$id-db" pg_isready -q -h 127.0.0.1 -U gadia && break
  sleep 0.5
done

echo "1. An unknown word prints the help"
code=0
gadia --rm -- unknown >"$work/out" 2>&1 || code=$?
[ "$code" = 64 ] || fail "the exit code should be 64, not $code"
grep -q "web | worker | migrate | keys" "$work/out" || fail "the help should list the words"

code=0
gadia --rm -e NODE_ENV=development -- web >"$work/out" 2>&1 || code=$?
[ "$code" = 64 ] || fail "the development mode should be refused"
grep -q "NODE_ENV" "$work/out" || fail "the error should name NODE_ENV"

echo "2. The server refuses an empty database"
if gadia --rm -- web >"$work/out" 2>&1; then fail "the server should have stopped"; fi
grep -qi "migration" "$work/out" || fail "the error should mention migrations"

echo "3. The migration can run twice"
gadia --rm -- migrate >"$work/out" 2>&1 || fail "first migration"
gadia --rm -- migrate >"$work/out" 2>&1 || fail "second migration"

echo "4. The server answers, with the page and its version"
gadia -d --name "$id-web" -v "$id:/data" -- web >/dev/null
gadia -d --name "$id-worker" -v "$id:/data" -- worker >/dev/null
gadia -d --name "$id-locked" --tmpfs /data:mode=0555 -- web >/dev/null
wait_status "$id-web" 200
grep -q "<gadia-root" <<<"$(get "$id-web" /)" || fail "the page should be served"
grep -q "\"version\":\"$version\(-local\)\{0,1\}\"" <<<"$(get "$id-web" /api)" || fail "the version should be $version"

echo "5. The process is not root"
[ "$(docker exec "$id-web" id -u)" = 1000 ] || fail "the user should be 1000"

echo "6. A folder that cannot be written is reported"
wait_status "$id-locked" 503
grep -q "EACCES" <<<"$(docker logs "$id-locked" 2>&1)" || fail "the log should name the cause"

echo "7. Files survive a new container"
docker exec "$id-web" sh -c 'echo kept >/data/files/kept' || fail "/data should be writable"
docker rm -f "$id-web" >/dev/null
gadia -d --name "$id-web" -v "$id:/data" -- web >/dev/null
[ "$(docker exec "$id-web" cat /data/files/kept)" = kept ] || fail "the file should remain"
wait_status "$id-web" 200

echo "8. The server and the worker stop cleanly"
grep -q "Starting worker" <<<"$(docker logs "$id-worker" 2>&1)" || fail "the worker should start"
for name in worker web; do
  start=$(date +%s)
  docker stop -t 15 "$id-$name" >/dev/null
  [ $(($(date +%s) - start)) -lt 10 ] || fail "$name should stop in less than 10 s"
  code=$(docker inspect -f '{{.State.ExitCode}}' "$id-$name")
  [ "$code" = 0 ] || fail "$name should stop with exit code 0, not $code"
done

echo "9. The page still opens when the database stops"
docker start "$id-web" >/dev/null
wait_status "$id-web" 200
docker stop "$id-db" >/dev/null
wait_status "$id-web" 503
grep -q "<gadia-root" <<<"$(get "$id-web" /)" || fail "the page should be served without the database"

echo "10. The image holds no secret"
docker history --no-trunc --format '{{.CreatedBy}}' "$image" >"$work/history"
if grep -E '(KEY|PASSWORD|SECRET)[A-Z0-9_]*=' "$work/history"; then fail "a secret is in the history"; fi
docker export "$id-web" | tar -t | grep '^app/' | grep -v '/node_modules/' >"$work/files"
if grep -E '(^|/)\.(env|git)(/|\.|$)|\.(pem|key)$' "$work/files"; then fail "a private file is in the image"; fi

echo "OK"
