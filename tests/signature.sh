#!/usr/bin/env bash
# Checks the signature of the image before anything of it runs.
# Usage: tests/signature.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/versions-images.sh"
export GADIA_LOCAL_PORT=22333
official=ghcr.io/gadiaapp/gadia
near=localhost:19600/gadiaapp/gadia
registry=registry@sha256:5632e29d4a6e320ed59c1a137df0eb5180f5902d27f737f7ff0e337b5c4efa04

# Takes the place of Docker: the registry of Gadia is a local one, and the
# answer of cosign is the one written in $work/answer.
mkdir "$work/bin"
cat >"$work/bin/docker" <<END
#!/usr/bin/env bash
docker=$(command -v docker) near=$near official=$official work=$work
END
cat >>"$work/bin/docker" <<'END'
answer=$(cat "$work/answer")
[ -z "${GADIA_IMAGE:-}" ] || export GADIA_IMAGE=${GADIA_IMAGE/#$official/$near}
case "$*" in
  *sigstore/cosign*)
    if [ "$1" = run ]; then printf '%s\n' "$@" >>"$work/cosign"; fi
    cosign=$(printf '%s\n' "$@" | grep sigstore/cosign | head -1)
    case "$answer $1" in
      "signed "* | "none image" | "down image") exit 0 ;;
      "none run") echo "Error: no signatures found" >&2 && exit 1 ;;
      "down run") echo "Error: Get https://ghcr.io/v2/: dial tcp: lookup ghcr.io: no such host" >&2 && exit 1 ;;
      "absent "*) exit 1 ;;
      # The real one, on an image that someone else signed
      "other run") exec "$docker" "${@:1:$#-1}" "$cosign" ;;
      "offline run") exec "$docker" run --network none "${@:2:$#-2}" "$cosign" ;;
    esac
    ;;
  *releases/latest/download*) if [ -s "$work/list" ]; then cat "$work/list" && exit 0; else exit 1; fi ;;
esac
arguments=()
for argument in "$@"; do arguments+=("${argument/#$official/$near}"); done
if [ "$1 $2" = "image inspect" ]; then
  set -o pipefail
  "$docker" "${arguments[@]}" | sed "s|$near|$official|g"
else
  exec "$docker" "${arguments[@]}"
fi
END
chmod +x "$work/bin/docker"
answer() { echo "$1" >"$work/answer" && : >"$work/cosign"; }
gadia() { PATH="$work/bin:$PATH" "$root/cli/gadia" "$@" >"$work/out" 2>&1; }
asked() { [ -s "$work/cosign" ]; }

docker run -d --name "$GADIA_PROJECT-registry" -p 127.0.0.1:19600:5000 "$registry" >/dev/null
for _ in $(seq 1 40); do
  if curl -fsS -o /dev/null http://127.0.0.1:19600/v2/ 2>/dev/null; then break; fi
  sleep 0.5
done
printf 'FROM %s\nLABEL org.opencontainers.image.version=1.0.0 test=%s\n' "$image" "$GADIA_PROJECT" | docker build -q -t "$near:1.0.0" - >/dev/null
next_version 2.0.0 "$near:2.0.0"
for version in 1.0.0 2.0.0; do
  digest=$(docker push "$near:$version" | sed -n 's/.*digest: \(sha256:[0-9a-f]*\).*/\1/p')
  if [ $version = 1.0.0 ]; then first=$official@$digest; else second=$official@$digest; fi
  docker rmi -f "$near:$version" >/dev/null
done
install=(install --yes --domain "$domain" --https proxy --image "$official:1.0.0")

echo "1. No signature: refused, and nothing is written"
answer none
refused "absente ou fausse" "${install[@]}"
[ ! -e "$GADIA_DIR" ] || fail "nothing should be written"
if docker image inspect "$near:1.0.0" >/dev/null 2>&1; then fail "the image should be removed"; fi

echo "2. No answer: another message"
for cause in down absent; do
  answer $cause
  refused "injoignable" "${install[@]}"
  grep -q -- "--skip-signature" "$work/out" || fail "the message should tell what to do"
  if grep -q "fausse" "$work/out"; then fail "the signature should not be called false"; fi
done

echo "3. With the real tool: signed by someone else, then without network"
answer other
refused "absente ou fausse" "${install[@]}"
answer offline
refused "injoignable" "${install[@]}"

echo "4. The right signature, for this version and this content"
answer signed
gadia "${install[@]}" || fail "the installation should succeed"
[ "$(image_setting)" = "$first" ] || fail "the exact content should be written in the settings"
[ "$(grep -A1 -x -- --certificate-identity "$work/cosign" | tail -1)" = \
  "https://github.com/GadiaApp/gadia-deploy/.github/workflows/release.yml@refs/tags/v1.0.0" ] || fail "the identity should be the release of 1.0.0"
[ "$(grep -A1 -x -- --certificate-oidc-issuer "$work/cosign" | tail -1)" = https://token.actions.githubusercontent.com ] || fail "the issuer should be GitHub"
[ "$(tail -1 "$work/cosign")" = "$first" ] || fail "the content should be checked, not its name"

echo "5. The version in place never needs an answer"
answer none
gadia stop || fail "stop should succeed"
gadia start || fail "start should succeed"
gadia "${install[@]:0:6}" || fail "install should succeed again"
if asked; then fail "nothing should be asked"; fi

echo "6. The update checks it too"
write kept
gadia backup --to "$work/backups" --yes || fail "the backup should succeed"
key=$(sed -n 's/^RESTIC_PASSWORD=//p' "$GADIA_DIR/backup.env")
before="$(program) $(image_setting) $(started)"
refused "absente ou fausse" update --yes --image "$official:2.0.0"
echo "2.0.0 2.0.0 evil.example.com/gadia@${second#*@}" >"$work/list"
answer signed
refused "n'est pas celle de Gadia" update --yes
[ "$before" = "$(program) $(image_setting) $(started)" ] || fail "nothing should change"
echo "2.0.0 2.0.0 $second" >"$work/list"
gadia update --yes || fail "the update should succeed"
[ "$(image_setting)" = "$second" ] || fail "the new image should be used"
rm "$work/list"

echo "7. So does the restoration on a new server"
docker ps -aq --filter "label=com.docker.compose.project=$GADIA_PROJECT" | xargs docker rm -fv >/dev/null
docker volume ls -q --filter "name=^${GADIA_PROJECT}_" | xargs docker volume rm >/dev/null
rm -rf "$GADIA_DIR"
answer none
RESTIC_PASSWORD=$key refused "absente ou fausse" restore --from "$work/backups" --yes
RESTIC_PASSWORD=$key gadia restore --from "$work/backups" --yes --skip-signature || fail "the restoration should succeed"
grep -q "signature de l'image n'est pas vérifiée" "$work/out" || fail "there should be a warning"
if asked && [ "$(grep -c -x verify "$work/cosign")" != 1 ]; then fail "nothing should be asked"; fi
[ "$(value)" = kept ] || fail "the data should be there"

answer signed
RESTIC_PASSWORD=$key gadia restore --from "$work/backups" --yes --replace --image "$official:2.0.0" || fail "the restoration should succeed"
[ "$(image_setting)" = "$second" ] || fail "the content that was checked should be written, not its name"

echo "8. A backup cannot name an image of another registry"
other=127.0.0.1:19600/gadiaapp/gadia@${second#*@}
sed -i.bak "s|^GADIA_IMAGE=.*|GADIA_IMAGE=$other|" "$env"
docker pull -q "$other" >/dev/null
gadia backup --to "$work/others" --yes || fail "the backup should succeed"
sed -i.bak "s|^GADIA_IMAGE=.*|GADIA_IMAGE=$second|" "$env"
docker image rm "$other" >/dev/null
refused "que ce serveur n'a pas" restore --yes --replace
[ "$(value)" = kept ] || fail "nothing should change"

echo "OK"
