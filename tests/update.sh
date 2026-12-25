#!/usr/bin/env bash
# Updates an installation to another version. Usage: tests/update.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/versions-images.sh"
export GADIA_LOCAL_PORT=17333 GADIA_HTTP_PORT=17080 GADIA_HTTPS_PORT=17443

gadia() { "$root/cli/gadia" "$@" >"$work/out" 2>&1; }
installed() { "$GADIA_DIR/bin/gadia" "$@" >"$work/out" 2>&1; }

new=gadia-next:$$
next_version 1000.2.0 "$new"
printf 'FROM %s\nLABEL org.opencontainers.image.version=0.0.1 test=%s\n' "$image" "$GADIA_PROJECT" | docker build -q -t "gadia-old:$$" - >/dev/null
printf 'FROM %s\nUSER root\nRUN rm -r /usr/local/share/gadia\nLABEL org.opencontainers.image.version=1000.3.0 test=%s\n' "$image" "$GADIA_PROJECT" | docker build -q -t "gadia-bare:$$" - >/dev/null

openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj "/CN=$domain" -addext "subjectAltName=DNS:$domain" \
  -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
docker tag "$image" "gadia-current:$$"
image=gadia-current:$$
gadia install --yes --image "$image" --domain "$domain" --https files --cert "$work/cert.pem" --key "$work/key.pem" ||
  fail "the installation should succeed"
[ "$(cd "$GADIA_DIR/bin" && ls)" = gadia ] || fail "the command should be a single file"
write kept
echo "services: { web: { environment: { PROOF: kept } } }" >"$GADIA_DIR/compose.override.yml"
installed start || fail "start"
secrets >"$work/secrets"
entrance=https://$domain:$GADIA_HTTPS_PORT
new_admin Jade Brun || fail "an administrator should be created"
open_session "$login" "$code" || fail "the account should be opened"

ready() { curl -kfsS -o /dev/null --resolve "$domain:$GADIA_HTTPS_PORT:127.0.0.1" "https://$domain:$GADIA_HTTPS_PORT/api/health/ready"; }

echo "1. Refused before Gadia is stopped"
before=$(started)
program=$(program)
gadia() { installed "$@"; }
refused "introuvable" update --yes --image gadia-nothing:0
refused "gadia restore" update --yes --image "gadia-old:$$"
refused "ne contient pas" update --yes --image "gadia-bare:$$"
refused "gadia update" install --yes --image "$new"
gadia backup --to "$work/backups" --yes || fail "the backup should succeed"
mv "$work/backups" "$work/away"
refused "sauvegarde" update --yes --image "$new"
mv "$work/away" "$work/backups"
printf 'non\n' | gadia update --image "$new" && fail "a refusal should stop the update"
gadia update --yes --image "$image" || fail "an update to the same version should succeed"
grep -q "déjà à jour" "$work/out" || fail "the command should say that there is nothing to do"
[ "$before $program" = "$(started) $(program)" ] || fail "Gadia should not have changed"
clean

echo "2. The update"
backups=$(gadia backup --list && wc -l <"$work/out")
(
  : >"$work/visits"
  while [ ! -e "$work/done" ]; do
    printf '%s %s\n' "$(date +%s)" "$(curl -ks -m 2 -o "$work/page" -w '%{http_code}' --resolve "$domain:$GADIA_HTTPS_PORT:127.0.0.1" "https://$domain:$GADIA_HTTPS_PORT/")" >>"$work/visits"
    if grep -q "revient dans un instant" "$work/page" 2>/dev/null; then touch "$work/shown"; fi
    sleep 0.2
  done
) &
gadia update --yes --image "$new" || { touch "$work/done"; fail "the update should succeed"; }
touch "$work/done"
wait
ready || fail "Gadia should answer"
[ "$(session_status)" = 200 ] || fail "nobody should be signed out"
[ "$(image_setting)" = "$new" ] || fail "the new version should be used"
gadia status || fail "status"
grep -q "Version : 1000.2.0" "$work/out" || fail "status should show the new version"
[ "$(value)" = kept ] || fail "the data should be kept"
[ "$(sql "select added from proof")" = yes ] || fail "the migration should have run"
[ "$(in_files 'cat files/files/proof')" = kept ] || fail "the files should be kept"
secrets | diff "$work/secrets" - || fail "the settings should be kept"
[ "$(docker exec "$GADIA_PROJECT-web-1" printenv PROOF)" = kept ] || fail "the changes of Compose should be kept"
grep -q '^# 1000.2.0$' "$GADIA_DIR/bin/gadia" || fail "the command should be the one of the new version"
docker exec "$GADIA_PROJECT-caddy-1" grep -q '^# 1000.2.0$' /etc/caddy/common.caddy || fail "Caddy should have the new files"
[ "$(docker inspect "$GADIA_PROJECT-caddy-1" --format '{{.State.StartedAt}}')" \> "$before" ] || fail "Caddy should have restarted"
[ -e "$work/shown" ] || fail "the page should be shown during the update"
gadia backup --list
[ "$(wc -l <"$work/out")" -eq $((backups + 1)) ] || fail "a backup should be made before the update"
clean
awk '$2 != 200 { if (!first) first = $1; last = $1 } END { print "   unavailable for " (last - first + 1) "s" }' "$work/visits"

echo "3. Nothing more to do"
before=$(started)
gadia update --yes --image "$new" || fail "the command should succeed"
[ "$before" = "$(started)" ] || fail "Gadia should not have restarted"

echo "4. Another version fails: Caddy also takes its former files back"
next_version 1000.3.0 "gadia-worker:$$" 'RUN sed -i "s|exec node ace.js worker|exit 1|" /usr/local/bin/gadia-entrypoint'
if gadia update --yes --skip-backup --image "gadia-worker:$$"; then fail "the update should fail"; fi
ready || fail "Gadia should answer"
[ "$(image_setting)" = "$new" ] || fail "the former version should be used"
[ "$(session_status)" = 200 ] || fail "nobody should be signed out by the way back"
if docker exec "$GADIA_PROJECT-caddy-1" grep -q '^# 1000.3.0$' /etc/caddy/common.caddy; then fail "Caddy should have the former files"; fi
[ "$(value)" = kept ] || fail "the data should be kept"
clean

echo "OK"
