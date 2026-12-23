#!/usr/bin/env bash
# Installs from the single file of a release, without the sources.
# Usage: tests/standalone.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/versions-images.sh"
export GADIA_LOCAL_PORT=21333
first=gadia:$GADIA_PROJECT-1 second=gadia:$GADIA_PROJECT-2 empty=gadia:$GADIA_PROJECT-3
docker build -q -t "$first" - >/dev/null <<END
FROM $image
USER root
RUN echo '# 1.0.0' >>/usr/local/share/gadia/compose/caddy/common.caddy && echo '# 1.0.0' >>/usr/local/share/gadia/cli/gadia
USER node
LABEL org.opencontainers.image.version=1.0.0 test=$GADIA_PROJECT
END
next_version 2.0.0 "$second"
printf 'FROM %s\nLABEL test=%s\n' "$restic" "$GADIA_PROJECT" | docker build -q -t "$empty" - >/dev/null
mkdir "$work/alone"
for name in first second empty; do "$root/scripts/bundle.sh" "${!name}" "$work/alone/$name"; done
run() {
  local name=$1
  shift
  (cd "$work/alone" && bash "./$name" "$@" >"$work/out" 2>&1)
}
installed() { [ "$(tail -1 "$GADIA_DIR/bin/gadia")" = "# $1" ] && [ "$(tail -1 "$GADIA_DIR/caddy/common.caddy")" = "# $1" ]; }

echo "1. An image without the program is refused, and nothing is written"
if run empty install --yes --domain "$domain" --https proxy; then fail "the image should be refused"; fi
grep -q "ne contient pas" "$work/out" || fail "the message should tell why"
[ ! -e "$GADIA_DIR" ] || fail "nothing should be written"

# Next to another project of the server
mkdir -p "$work/other/download"
echo "services: {}" >"$work/other/compose.yml"
cp "$work/alone/first" "$work/other/download/gadia"
(unset GADIA_DIR && bash "$work/other/download/gadia" status >"$work/out" 2>&1) || true
if grep -qF "$work/other" "$work/out"; then fail "the folder of another project should not be used"; fi

echo "2. The file is enough to install"
run first install --yes --domain "$domain" --https proxy || fail "the installation should succeed"
[ "$(image_setting)" = "$first" ] || fail "the image of the file should be used"
installed 1.0.0 || fail "the files should be those of the image"
gadia() { "$GADIA_DIR/bin/gadia" "$@" >"$work/out" 2>&1; }
gadia status || fail "status should succeed"
gadia install --yes --domain autre.example.com || fail "the installed command should change the domain"
installed 1.0.0 || fail "the files should not change"
write kept
gadia backup --to "$work/backups" --yes || fail "the backup should succeed"

echo "3. The file of another version does not change this one"
before=$(program)
if run second install --yes; then fail "the installation should be refused"; fi
grep -q "gadia update" "$work/out" || fail "the message should tell how to update"
[ "$before" = "$(program)" ] || fail "no file should change"

echo "4. A new server gets the program of its backup"
key=$(sed -n 's/^RESTIC_PASSWORD=//p' "$GADIA_DIR/backup.env")
docker ps -aq --filter "label=com.docker.compose.project=$GADIA_PROJECT" | xargs docker rm -fv >/dev/null
docker volume ls -q --filter "name=^${GADIA_PROJECT}_" | xargs docker volume rm >/dev/null
rm -rf "$GADIA_DIR"
RESTIC_PASSWORD=$key run second restore --from "$work/backups" --yes || fail "the restoration should succeed"
[ "$(value)" = kept ] || fail "the data should be there"
installed 1.0.0 || fail "the files should be those of the restored version"

echo "5. So does a server with a newer version"
gadia update --yes --skip-backup --image "$second" || fail "the update should succeed"
installed 2.0.0 || fail "the files should be those of the new version"
RESTIC_PASSWORD=$key gadia restore --from "$work/backups" --yes --replace || fail "the restoration should succeed"
installed 1.0.0 || fail "the files should be those of the restored version"
ready || fail "Gadia should answer"
clean

echo "OK"
