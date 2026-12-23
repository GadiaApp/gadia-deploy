#!/usr/bin/env bash
# Interrupts or breaks a restoration: the data in place must survive.
# Usage: tests/restore-failures.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_LOCAL_PORT=15333

# KILL_AT=<pattern>: the command is killed before this call to Docker
docker_path=$(command -v docker)
mkdir "$work/bin"
cat >"$work/bin/docker" <<END
#!/usr/bin/env bash
if [ -n "\${KILL_AT:-}" ] && [[ "\$*" == *\$KILL_AT* ]]; then
  read -r pid _ <"$GADIA_DIR/.lock/pid"
  touch "$work/killed"
  kill -9 "\$pid"
  exit 137
fi
exec "$docker_path" "\$@"
END
chmod +x "$work/bin/docker"
gadia() { PATH="$work/bin:$PATH" "$root/cli/gadia" "$@" >"$work/out" 2>&1; }

content() {
  sql "select value from proof"
  in_files 'cat files/files/proof'
  grep '^APP_KEY=' "$env"
}
started() { docker inspect "$GADIA_PROJECT-web-1" --format '{{.State.StartedAt}}'; }
unchanged() {
  content | diff "$work/content" - || fail "the data in place should not change"
  curl -fsS -o /dev/null "http://127.0.0.1:$GADIA_LOCAL_PORT/api/health/ready" || fail "Gadia should answer"
}
write() {
  sql "drop table if exists proof; create table proof as select '$1' as value"
  in_files "mkdir -p files/files; echo '$1' >files/files/proof"
}

gadia install --yes --image "$image" --domain "$domain" --https proxy || fail "the installation should succeed"
write old
gadia backup --to "$work/backups" --yes || fail "the backup should succeed"
write new
content >"$work/content"

echo "1. Refused before Gadia is stopped"
before=$(started)
refused "--replace" restore --yes
printf '1\nautre.example.com\n' | gadia restore && fail "a wrong domain should be refused"
grep -q "annulée" "$work/out" || fail "the restoration should be cancelled"
RESTIC_PASSWORD=ABCD-ABCD refused "clé" restore --from "$work/backups" --yes --replace
refused "image" restore --yes --replace --image gadia-nothing:0
refused "introuvable" restore --yes --replace --snapshot 00000000
docker run --rm -v "$work:/work" --entrypoint cp "$restic" -a /work/backups /work/damaged
docker run --rm -v "$work/damaged:/repo" --entrypoint sh "$restic" -c '
  for f in $(find /repo/data -type f -size +8k); do chmod 600 $f; dd if=/dev/zero of=$f bs=1 count=64 conv=notrunc 2>/dev/null; done'
refused "abîmée" restore --from "$work/damaged" --yes --replace
mkdir "$work/empty"
docker run --rm --network none -e RESTIC_PASSWORD="$(sed -n 's/^RESTIC_PASSWORD=//p' "$GADIA_DIR/backup.env")" \
  -e RESTIC_REPOSITORY=/repo -v "$work/empty:/repo" "$restic" init --no-cache >/dev/null
refused "pas de sauvegarde" restore --from "$work/empty" --yes --replace
[ "$before" = "$(started)" ] || fail "Gadia should not have stopped"
unchanged

# killed <pattern>
killed() {
  rm -f "$work/killed"
  if KILL_AT=$1 gadia restore --yes --replace; then fail "the restoration should be killed"; fi
  [ -e "$work/killed" ] || fail "the restoration never reached: $1"
}

echo "2. Killed while the data is being loaded"
killed " pg_restore "
unchanged
gadia start || fail "start"
unchanged

echo "3. Killed between the database and the files"
killed "mv files files.previous"
gadia start || fail "start should go back to the former data"
grep -q "interrompue" "$work/out" || fail "start should explain what it does"
unchanged

echo "4. Killed before the start"
killed "--remove-orphans"
refused "restauration" backup
gadia start || fail "start should finish the restoration"
[ "$(sql "select value from proof")" = old ] || fail "the restored data should be there"
[ ! -e "$GADIA_DIR/restore.state" ] || fail "the restoration should be over"
write new

echo "5. A version that does not start"
docker build -q -t "gadia-broken-$$" - >/dev/null <<END
FROM $image
ENTRYPOINT ["false"]
END
broken=0
gadia restore --yes --replace --image "gadia-broken-$$" || broken=$?
docker rmi -f "gadia-broken-$$" >/dev/null
[ "$broken" = 1 ] || fail "the restoration should fail"
grep -q "données précédentes" "$work/out" || fail "the command should say that the former data is back"
unchanged
grep -q "^GADIA_IMAGE=$image$" "$env" || fail "the former version should be back"

echo "6. The same backup then works, with questions"
printf '1\n%s\n' "$domain" | gadia restore || fail "the restoration should succeed"
[ "$(sql "select value from proof")" = old ] || fail "the restored data should be there"

echo "7. Another version finishes it, with its own files"
docker build -q -t "gadia-other-$$" - >/dev/null <<END
FROM $image
USER root
RUN echo '# other' >>/usr/local/share/gadia/cli/gadia
USER node
END
killed "--remove-orphans"
gadia restore --image "gadia-other-$$" || fail "the restoration should finish"
[ "$(tail -1 "$GADIA_DIR/bin/gadia")" = "# other" ] || fail "the command should be the one of this version"
[ ! -e "$GADIA_DIR/update" ] || fail "nothing should be left"
docker ps -aq --filter "label=com.docker.compose.project=$GADIA_PROJECT" | xargs docker rm -fv >/dev/null
docker rmi -f "gadia-other-$$" >/dev/null

echo "Everything works."
