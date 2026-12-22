#!/usr/bin/env bash
# Breaks an update in several ways: the former version must come back with its
# data. Usage: tests/update-failures.sh [image] [version|interrupted]
set -euo pipefail

image=${1:-gadia:dev} part=${2:-all}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/broken-docker.sh"
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/versions-images.sh"
export GADIA_LOCAL_PORT=48333 GADIA_TIMEOUT=90
if [ "$part" = interrupted ]; then GADIA_LOCAL_PORT=48433; fi

"$root/cli/gadia" install --yes --image "$image" --domain "$domain" --https proxy >"$work/out" 2>&1 || fail "the installation should succeed"
gadia() { PATH="$work/bin:$PATH" "$GADIA_DIR/bin/gadia" "$@" >"$work/out" 2>&1; }
write kept
secrets >"$work/secrets"
program=$(program)

new=gadia-next:$$
next_version 0.2.0 "$new"

# former: the version, the data, the settings and the command of before
former() {
  ready || fail "Gadia should answer"
  [ "$(value)" = kept ] || fail "the data should be the former one"
  [ "$(sql "select count(*) from information_schema.columns where table_name = 'proof'")" = 1 ] || fail "the schema should be the former one"
  [ "$(in_files 'cat files/files/proof')" = kept ] || fail "the files should be kept"
  [ "$(image_setting)" = "$image" ] || fail "the version should be the former one"
  [ "$(docker inspect "$GADIA_PROJECT-web-1" --format '{{.Config.Image}}')" = "$image" ] || fail "the former version should run"
  secrets | diff "$work/secrets" - || fail "the settings should be kept"
  [ "$program" = "$(program)" ] || fail "the program should be the former one"
  clean
}

if [ "$part" != interrupted ]; then
  echo "1. A migration fails halfway"
  next_version 0.2.0 "gadia-migration:$$" 'COPY broken.js /app/database/migrations/2999000000001_broken.js'
  if gadia update --yes --image "gadia-migration:$$"; then fail "the update should fail"; fi
  grep -q "does_not_exist" "$work/out" || fail "the cause should be shown"
  grep -q "de nouveau en place" "$work/out" || fail "the command should say that the former version is back"
  former

  echo "2. The new version does not start"
  next_version 0.2.0 "gadia-web:$$" 'RUN echo "process.exit(1)" >/app/bin/server.js'
  if gadia update --yes --image "gadia-web:$$"; then fail "the update should fail"; fi
  former

  echo "3. The disk is full when Gadia stops"
  broken full "stop web worker" update --yes --image "$new"
  rmdir "$GADIA_DIR/restore.state.new" "$GADIA_DIR/gadia.env.previous.new"
  former

  echo "4. The database fails while going back"
  broken fail "rename to gadia_restored" update --yes --image "gadia-web:$$"
  gadia start || fail "start should finish going back"
  former

  echo "5. Killed before a version that does not start"
  broken kill "--remove-orphans" update --yes --image "gadia-web:$$"
  if gadia start; then fail "this version should not start"; fi
  grep -q "gadia update --cancel" "$work/out" || fail "start should say how to go back"
  gadia update --cancel --yes || fail "going back should work"
  former
fi

if [ "$part" != version ]; then
  for at in "alter database gadia rename to gadia_previous" "create database gadia_restored template" "bin/gadia.new"; do
    echo "6. Killed before: $at"
    broken kill "$at" update --yes --image "$new"
    gadia start || fail "start should go back"
    grep -q "interrompue" "$work/out" || fail "start should explain what it does"
    former
  done

  echo "7. Killed while going back"
  next_version 0.2.0 "gadia-web:$$" 'RUN echo "process.exit(1)" >/app/bin/server.js'
  broken kill "rename to gadia_restored" update --yes --image "gadia-web:$$"
  gadia start || fail "start should finish going back"
  former

  echo "8. Killed once the exchange is done"
  broken kill "--remove-orphans" update --yes --image "$new"
  gadia start || fail "start should finish the update"
  ready || fail "Gadia should answer"
  [ "$(image_setting)" = "$new" ] || fail "the new version should be used"
  [ "$(value)" = kept ] && [ "$(sql "select added from proof")" = yes ] || fail "the data should be migrated"
  clean
fi
echo "OK"
