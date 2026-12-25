#!/usr/bin/env bash
# Destroys an installation and restores it, then restores over another one.
# Usage: tests/restore.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_LOCAL_PORT=14333

gadia() { "$root/cli/gadia" "$@" >"$work/out" 2>&1; }
content() {
  sql "select count(*), md5(string_agg(value, ',' order by id)) from proof"
  docker run --rm -v "${GADIA_PROJECT}_files:/data" --entrypoint sh "$restic" -c \
    'cd /data/files && find . -type f ! -name ".health*" -exec sha256sum {} + | sort && find . ! -name ".health*" -exec stat -c "%n %a %u %g" {} + | sort'
}
secrets() { grep -E '^(APP_KEY|MFA_KEY_BASE64|DB_PASSWORD)=' "$env" | sort; }
ready() { curl -fsS -o /dev/null "http://127.0.0.1:$GADIA_LOCAL_PORT/api/health/ready"; }
repository() { docker run --rm -v "$work/backups:/repo" --entrypoint sh "$restic" -c 'find /repo -type f | sort | xargs sha256sum | sha256sum'; }
destroy() {
  docker ps -aq --filter "label=com.docker.compose.project=$GADIA_PROJECT" | xargs docker rm -fv >/dev/null
  docker volume ls -q --filter "name=^${GADIA_PROJECT}_" | xargs docker volume rm >/dev/null
  rm -rf "$GADIA_DIR"
}

gadia install --yes --image "$image" --domain "$domain" --https proxy || fail "the installation should succeed"
sql "create table proof as select g as id, md5(g::text) as value from generate_series(1, 20000) g"
in_files 'mkdir -p files/files; echo "the content" >files/files/proof; chmod 600 files/files/proof; echo "é" >"files/files/un nom à part"'
echo "services: { web: { environment: { PROOF: kept } } }" >"$GADIA_DIR/compose.override.yml"
gadia start || fail "start"
new_admin Jade Brun || fail "an administrator should be created"
never_used=$login unused_code=$code
printf '%s\n' oui Karim Picard | gadia admin || fail "an administrator should be created"
open_session "$(shown Identifiant)" "$(shown Code)" || fail "the account should be opened"
[ "$(session_status)" = 200 ] || fail "the session should be open"
sql "insert into password_resets (token_hash, account_id, expires_at, created_at) select 'proof', id, now() + interval '1 day', now() from accounts limit 1"
gadia backup --to "$work/backups" --yes || fail "the backup should succeed"
[ "$(session_status)" = 200 ] || fail "a backup should not close the sessions"
content >"$work/content"
secrets >"$work/secrets"
former=$(sed -n 's/^GADIA_SERVER=//p' "$GADIA_DIR/backup.env")
key=$(sed -n 's/^RESTIC_PASSWORD=//p' "$GADIA_DIR/backup.env")
destroy

echo "1. A new server gets everything back, and leaves the backups alone"
before=$(repository)
refused "--from" restore --yes
RESTIC_PASSWORD=ABCD-ABCD refused "clé" restore --from "$work/backups" --yes
refused "introuvable" restore --from "$work/nothing" --yes
RESTIC_PASSWORD=$(printf '%s' "$key" | tr '[:upper:]' '[:lower:]' | tr -d -) gadia restore --from "$work/backups" --yes ||
  fail "the restoration should succeed"
ready || fail "Gadia should answer"
content | diff "$work/content" - || fail "the data should be the same"
secrets | diff "$work/secrets" - || fail "the secrets should be the same"
[ "$(session_status)" = 401 ] || fail "a session of the backup should be closed"
[ "$(sql "select (select count(*) from sessions) + (select count(*) from password_resets) + (select count(*) from email_checks) + (select count(*) from unfinished_sign_ins)")" = 0 ] ||
  fail "the sessions and the links of the backup should be removed"
kept=$cookies
open_session "$never_used" "$unused_code" || fail "a printed code that was not used should still work"
cookies=$kept
[ "$(docker exec "$GADIA_PROJECT-web-1" printenv PROOF)" = kept ] || fail "the changes of Compose should be kept"
[ "$(mode "$env")" = 600 ] || fail "gadia.env should be private"
grep -q "gadia backup --to" "$work/out" || fail "the command should say that backups are not set"
[ ! -e "$GADIA_DIR/backup.env" ] || fail "a trial server should not write to the backups"
[ "$before" = "$(repository)" ] || fail "the backups should not change"
for name in restore restore.env restore.state; do [ ! -e "$GADIA_DIR/$name" ] || fail "$name should be removed"; done

echo "2. The server replaces the former one"
destroy
RESTIC_PASSWORD=$key gadia restore --from "$work/backups" --yes --replace || fail "the restoration should succeed"
gadia backup || fail "the backups should go on"
sed -i.bak "s/^GADIA_SERVER=.*/GADIA_SERVER=$former/" "$GADIA_DIR/backup.env"
refused "autre serveur" backup

echo "3. Another installation, with its own domain and password, gets the data"
destroy
gadia install --yes --image "$image" --domain autre.example.com --https proxy || fail "the installation should succeed"
if secrets | diff -q "$work/secrets" - >/dev/null; then fail "the secrets should differ"; fi
RESTIC_PASSWORD=$key gadia restore --from "$work/backups" --yes --replace || fail "the restoration should succeed"
ready || fail "Gadia should answer"
content | diff "$work/content" - || fail "the data should be the same"
secrets | diff "$work/secrets" - || fail "the secrets should be the restored ones"
grep -q '^GADIA_DOMAIN=autre.example.com$' "$env" || fail "the domain of the server should be kept"
[ "$(docker exec "$GADIA_PROJECT-db-1" psql -U gadia -d postgres -Atc "select count(*) from pg_database where datname like 'gadia%'")" = 1 ] ||
  fail "the former database should be removed"
[ "$(in_files 'ls -A')" = files ] || fail "the former files should be removed"

echo "4. The settings are lost, but not the database"
rm "$env"
RESTIC_PASSWORD=$key refused "--replace" restore --from "$work/backups" --yes
RESTIC_PASSWORD=$key gadia restore --from "$work/backups" --yes --replace || fail "the restoration should succeed"
content | diff "$work/content" - || fail "the data should be the same"

echo "Everything works."
