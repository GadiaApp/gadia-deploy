#!/usr/bin/env bash
# Erases an installation, brings its data back, then fails to erase it.
# Usage: tests/reset.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_LOCAL_PORT=26333

gadia() { "$root/cli/gadia" "$@" >"$work/out" 2>&1; }
settings() { sort "$env"; }
ready() { curl -fsS -o /dev/null "http://127.0.0.1:$GADIA_LOCAL_PORT/api/health/ready"; }
backups() { restic_in "$work/backups" snapshots --json --tag gadia | grep -o '"short_id"' | wc -l; }
has_data() { [ "$(sql "select count(*) from proof")" = 1 ] && [ "$(in_files 'cat files/files/proof')" = "the content" ]; }
clean() {
  [ "$(docker exec "$GADIA_PROJECT-db-1" psql -U gadia -d postgres -Atc "select count(*) from pg_database where datname like 'gadia%'")" = 1 ] ||
    fail "one database should be left"
  [ "$(in_files 'ls -A')" = files ] || fail "one folder of files should be left"
  for name in restore.state gadia.env.previous gadia.env.restored; do
    [ ! -e "$GADIA_DIR/$name" ] || fail "$name should be removed"
  done
}

gadia install --yes --image "$image" --domain "$domain" --https proxy || fail "the installation should succeed"
sql "create table proof as select 1 as id"
in_files 'mkdir -p files/files; echo "the content" >files/files/proof'
new_admin Jade Brun || fail "an administrator should be created"
open_session "$login" "$code" || fail "the account should be opened"
settings >"$work/settings"

echo "1. Nothing is erased without a backup or a clear answer"
refused "skip-backup" reset --yes
gadia backup --to "$work/backups" --yes || fail "the backup should succeed"
if printf 'oui\n' | gadia reset; then fail "another word than the domain should be refused"; fi
refused "option inconnue" reset --unknown
mv "$work/backups" "$work/away"
refused "rien n'a été effacé" reset --yes
mv "$work/away" "$work/backups"
has_data || fail "the data should be kept"
[ "$(session_status)" = 200 ] || fail "the session should stay open"
clean

echo "2. Everything is erased, except the settings of the server"
before=$(backups)
printf '%s\n' "$domain" oui Karim Picard | gadia reset || fail "the data should be erased"
ready || fail "Gadia should answer"
[ "$(sql "select to_regclass('proof') is null")" = t ] || fail "the former database should be gone"
[ "$(sql "select string_agg(login, ',') from accounts")" = karim.picard ] || fail "only the new administrator should exist"
[ "$(in_files 'find . -name proof')" = "" ] || fail "the files should be gone"
[ "$(session_status)" = 401 ] || fail "the former session should be closed"
settings | diff "$work/settings" - || fail "the settings should be kept"
[ "$(backups)" -eq $((before + 1)) ] || fail "a backup should be made first"
clean
open_session "$(shown Identifiant)" "$(shown Code)" || fail "the new administrator should be able to sign in"

echo "3. A restoration after an interrupted reset brings the data back"
printf 'step=starting\norigin=\nadopt=\noverride=\nkind=reset\n' >"$GADIA_DIR/restore.state"
gadia restore --yes --replace || fail "the restoration should succeed"
has_data || fail "the data should be back"
clean

echo "4. A failure gives the data back"
echo 'services: { migrate: { command: [unknown] } }' >"$GADIA_DIR/compose.override.yml"
refused "de nouveau en place" reset --yes --skip-backup
rm "$GADIA_DIR/compose.override.yml"
gadia start || fail "Gadia should start again"
has_data || fail "the data should be back"
clean

echo "Everything works."
