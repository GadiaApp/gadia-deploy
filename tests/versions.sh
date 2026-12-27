#!/usr/bin/env bash
# Looks for new versions in a list, and goes through the mandatory ones.
# Usage: tests/versions.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/versions-images.sh"
export GADIA_LOCAL_PORT=19333
registry=registry@sha256:5632e29d4a6e320ed59c1a137df0eb5180f5902d27f737f7ff0e337b5c4efa04
gadia() { "$GADIA_DIR/bin/gadia" "$@" >"$work/out" 2>&1; }

docker run -d --name "$GADIA_PROJECT-registry" -p 127.0.0.1:19500:5000 "$registry" >/dev/null
for _ in $(seq 1 40); do
  if curl -fsS -o /dev/null http://127.0.0.1:19500/v2/ 2>/dev/null; then break; fi
  sleep 0.5
done
# publish <version>: leaves the name of the image, with its digest, in $published
publish() {
  local name=localhost:19500/gadia:$1
  if [ "$1" = 0.1.0 ]; then
    printf 'FROM %s\nLABEL org.opencontainers.image.version=0.1.0 test=%s\n' "$image" "$GADIA_PROJECT" | docker build -q -t "$name" - >/dev/null
  else
    next_version "$1" "$name"
  fi
  published=localhost:19500/gadia@$(docker push "$name" | sed -n 's/.*digest: \(sha256:[0-9a-f]*\).*/\1/p')
  docker rmi "$name" >/dev/null
}
publish 0.1.0 && first=$published
publish 0.2.0 && second=$published
publish 0.10.0 && third=$published

# The list, on the default network of Docker
docker run -d --name "$GADIA_PROJECT-list" --entrypoint node "$image" -e '
  require("node:http").createServer((request, response) => {
    if (request.url === "/slow") return
    require("node:fs").readFile("/tmp/list", (error, body) => { response.statusCode = error ? 404 : 200; response.end(body ?? "") })
  }).listen(8080)' >/dev/null
address=$(docker inspect "$GADIA_PROJECT-list" --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}')
list() { docker exec -i "$GADIA_PROJECT-list" sh -c 'cat >/tmp/list' <<<"$1"; }
entry() { printf '{"version":"%s","image":"%s","from":"%s","notes":"https://example.com"}' "$1" "$2" "$3"; }
url() { sed -i.bak '/^GADIA_UPDATE_/d' "$env" && rm "$env.bak" && printf '%s\n' "$@" >>"$env"; }
# available <version or nothing>: what status says, always with success
available() {
  gadia status || fail "status should succeed"
  [ "$(sed -n 's/^Version disponible : \([^ ]*\).*/\1/p' "$work/out")" = "$1" ] || fail "the available version should be \"$1\""
}

"$root/cli/gadia" install --yes --image "$first" --domain "$domain" --https proxy >"$work/out" 2>&1 || fail "the installation should succeed"
write kept
url "GADIA_UPDATE_URL=http://$address:8080/"

echo "1. What status and doctor say"
all="{\"format\":1,\"versions\":[$(entry 0.2.0 "$second" 0.1.0),$(entry 0.10.0 "$third" 0.2.0),$(entry 0.11.0-rc.1 "$third" 0.1.0)]}"
list "$all"
available 0.10.0
gadia doctor || true
grep -q "Attention  Version : la version 0.10.0 est disponible" "$work/out" || fail "doctor should tell it"
list "{\"format\":1,\"versions\":[$(entry 0.1.0 "$first" 0.1.0)]}"
available ""
gadia update --yes || fail "the command should succeed"
grep -q "déjà à jour" "$work/out" || fail "nothing should be proposed"

echo "2. A list that cannot be used"
for bad in "" "[]" '{"format":2,"versions":[]}' '{"format":1,"versions":[null]}' \
  "{\"format\":1,\"versions\":[$(entry 0.2.0 "gadia:latest" 0.1.0)]}" \
  "{\"format\":1,\"versions\":[$(entry '0.2.0\u001b[2J' "$second" 0.1.0)]}"; do
  list "$bad"
  available ""
  refused "liste des versions" update --yes
done
url "GADIA_UPDATE_URL=http://$address:8080/slow"
begin=$SECONDS
available ""
[ $((SECONDS - begin)) -le 8 ] || fail "status should not wait"
list "$all"
url "GADIA_UPDATE_URL=http://$address:8080/" GADIA_UPDATE_CHECK=off
available ""
url "GADIA_UPDATE_URL=http://$address:8080/"

echo "3. No way to this version, or another content than announced"
list "{\"format\":1,\"versions\":[$(entry 0.10.0 "$third" 0.2.0)]}"
refused "directement" update --yes
list "{\"format\":1,\"versions\":[$(entry 0.3.0 "$second" 0.1.0)]}"
refused "ne correspond pas" update --yes

echo "4. The mandatory version comes first"
list "$all"
gadia update --yes || fail "the update should succeed"
grep -q "terminée : version 0.2.0" "$work/out" || fail "the mandatory version should be installed"
grep -q "terminée : version 0.10.0" "$work/out" || fail "the latest version should be installed"
ready || fail "Gadia should answer"
[ "$(image_setting)" = "$third" ] || fail "the latest version should be used"
[ "$(value)" = kept ] || fail "the data should be kept"
for former in "$first" "$second"; do
  if docker image inspect "$former" >/dev/null 2>&1; then fail "the former image should be removed"; fi
done
available ""

echo "5. The release candidates, only when they are asked for"
export GADIA_CANDIDATES_URL=http://$address:8080/
release() { printf '{"tag_name":"%s","draft":%s}' "$1" "$2"; }
list "[$(release v0.12.0-rc.2 false),$(release v0.12.0-rc.10 false),$(release v0.13.0-rc.1 true),$(release nightly false)]"
refused "ghcr.io/gadiaapp/gadia:0.12.0-rc.10 est introuvable" update --yes --candidate
grep -q "version d'essai" "$work/out" || fail "it should say what a release candidate is"
list "[$(release v0.10.0 false),$(release v0.10.0-rc.3 false)]"
gadia update --yes --candidate || fail "nothing newer is not an error"
grep -q "déjà à jour" "$work/out" || fail "nothing should be proposed"
for bad in "" '{"message":"rate limit"}'; do
  list "$bad"
  refused "versions d'essai" update --yes --candidate
done
refused "pas les deux" update --yes --candidate --image "$third"
clean

echo "OK"
