#!/usr/bin/env bash
# Breaks the exchange of a restoration, on a server in use and on a new one:
# no data may be lost, and a command must always lead out of it.
# Usage: tests/restore-recovery.sh [image] [used|new]: both by default
set -euo pipefail

image=${1:-gadia:dev} part=${2:-all}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_LOCAL_PORT=46333
if [ "$part" = new ]; then GADIA_LOCAL_PORT=46433; fi

# At the first call to Docker that contains $AT: DO=kill the command,
# DO=full (the disk of the settings), DO=fail this call
docker_path=$(command -v docker)
mkdir "$work/bin"
cat >"$work/bin/docker" <<END
#!/usr/bin/env bash
if [ -n "\${AT:-}" ] && [ ! -e "$work/reached" ] && [[ "\$*" == *\$AT* ]]; then
  touch "$work/reached"
  case "\$DO" in
    kill) read -r pid _ <"$GADIA_DIR/.lock/pid" && kill -9 "\$pid" && exit 137 ;;
    full) mkdir -p "$GADIA_DIR/restore.state.new" "$GADIA_DIR/gadia.env.previous.new" ;;
    fail) exit 1 ;;
  esac
fi
exec "$docker_path" "\$@"
END
chmod +x "$work/bin/docker"
gadia() { PATH="$work/bin:$PATH" "$root/cli/gadia" "$@" >"$work/out" 2>&1; }

# broken <kill|full|fail> <pattern> <arguments...>
broken() {
  local do=$1 at=$2
  shift 2
  rm -f "$work/reached"
  if DO=$do AT=$at gadia "$@"; then fail "\"$*\" should not succeed"; fi
  [ -e "$work/reached" ] || fail "the command never reached: $at"
}
value() { sql "select value from proof"; }
write() {
  sql "drop table if exists proof; create table proof as select '$1' as value"
  in_files "mkdir -p files/files; echo '$1' >files/files/proof"
}
# holds <value>: everywhere, and Gadia answers
holds() {
  [ "$(value)" = "$1" ] || fail "the database should hold the $1 data"
  [ "$(in_files 'cat files/files/proof')" = "$1" ] || fail "the files should be the $1 ones"
  [ "$(sed -n 's/^PROOF=//p' "$env")" = "$1" ] || fail "the settings should be the $1 ones"
  curl -fsS -o /dev/null "http://127.0.0.1:$GADIA_LOCAL_PORT/api/health/ready" || fail "Gadia should answer"
}
clean() {
  local name
  for name in restore restore.env restore.state gadia.env.previous gadia.env.restored; do
    [ ! -e "$GADIA_DIR/$name" ] || fail "$name should be removed"
  done
  [ "$(docker exec "$GADIA_PROJECT-db-1" psql -U gadia -d postgres -Atc "select count(*) from pg_database where datname like 'gadia%'")" = 1 ] ||
    fail "only one database should be left"
  [ "$(in_files 'ls -A')" = files ] || fail "only one folder of files should be left"
}
destroy() {
  docker ps -aq --filter "label=com.docker.compose.project=$GADIA_PROJECT" | xargs docker rm -fv >/dev/null
  docker volume ls -q --filter "name=^${GADIA_PROJECT}_" | xargs docker volume rm >/dev/null
  rm -rf "$GADIA_DIR"
}

docker build -q -t "gadia-broken-$$" - >/dev/null <<END
FROM $image
ENTRYPOINT ["false"]
END
on_finish="docker rmi -f gadia-broken-$$"

gadia install --yes --image "$image" --domain "$domain" --https proxy || fail "the installation should succeed"
echo PROOF=old >>"$env"
write old
gadia backup --to "$work/backups" --yes || fail "the backup should succeed"
cp "$env" "$work/school.env"
key=$(sed -n 's/^RESTIC_PASSWORD=//p' "$GADIA_DIR/backup.env")
sed -i.bak 's/^PROOF=.*/PROOF=new/' "$env"
rm "$env.bak"
write new

if [ "$part" != new ]; then
  echo "1. The disk is full when the exchange starts"
  broken full "stop web worker" restore --yes --replace
  rmdir "$GADIA_DIR/restore.state.new" "$GADIA_DIR/gadia.env.previous.new"
  holds new
  gadia start || fail "start"
  holds new
  clean

  echo "2. The database fails while going back"
  broken fail "datname = 'gadia_previous'" restore --yes --replace --image "gadia-broken-$$"
  if grep -q "de nouveau en place" "$work/out"; then
    holds new
  else
    gadia start || fail "start should go back to the former data"
  fi
  holds new
  clean

  echo "3. Killed before a version that does not start"
  broken kill "--remove-orphans" restore --yes --replace --image "gadia-broken-$$"
  if gadia start; then fail "this version should not start"; fi
  grep -q "restore --cancel" "$work/out" || fail "start should say how to go back"
  grep -q "restore --image" "$work/out" || fail "start should say how to change the version"
  refused "oui" restore --cancel
  gadia restore --cancel --yes || fail "going back should work"
  holds new
  clean

  echo "4. The same, then with a version that works"
  broken kill "--remove-orphans" restore --yes --replace --image "gadia-broken-$$"
  gadia restore --image "$image" || fail "another version should finish the restoration"
  holds old
  clean
  sed -i.bak 's/^PROOF=.*/PROOF=new/' "$env"
  rm "$env.bak"
  write new

  echo "5. The state is lost"
  broken kill "--remove-orphans" restore --yes --replace
  rm "$GADIA_DIR/restore.state"
  refused "restore --cancel" start
  gadia restore --cancel --yes || fail "going back should work"
  holds new
  clean

  echo "6. The database is in another volume: this is not a new server"
  cat >"$GADIA_DIR/compose.override.yml" <<END
volumes: { db: { name: ${GADIA_PROJECT}_elsewhere } }
END
  gadia start || fail "start"
  write new
  docker volume rm "${GADIA_PROJECT}_db" >/dev/null
  refused "--replace" restore --from "$work/backups" --yes
  holds new
fi
if [ "$part" = used ]; then
  echo "Everything works."
  exit 0
fi

echo "7. A new server, killed during the exchange"
destroy
export RESTIC_PASSWORD=$key
broken kill "mv files files.previous" restore --from "$work/backups" --yes --replace
refused "restore" start
gadia restore --from "$work/backups" --yes --replace || fail "the restoration should succeed"
holds old
clean
[ -f "$GADIA_DIR/backup.env" ] || fail "the backups should go on"

echo "8. A new server, killed before the start"
destroy
broken kill "--remove-orphans" restore --from "$work/backups" --yes --replace
gadia start || fail "start should finish the restoration"
holds old
clean
[ -f "$GADIA_DIR/backup.env" ] || fail "the backups should go on"

echo "9. Giving up on a new server"
destroy
broken kill "stop web worker" restore --from "$work/backups" --yes
refused "restore --cancel" install --yes --image "$image" --domain "$domain" --https proxy
gadia restore --cancel --yes || fail "giving up should work"
[ -z "$(ls -d "$env"* "$GADIA_DIR"/restore* 2>/dev/null)" ] || fail "the secrets of the school should be removed"
[ -z "$(docker volume ls -q --filter "name=^${GADIA_PROJECT}_backup")" ] || fail "the copy of the backup should be removed"
[ -z "$(docker volume ls -q --filter "name=^${GADIA_PROJECT}_db$")" ] || fail "the empty database should be removed"
gadia install --yes --image "$image" --domain "$domain" --https proxy || fail "the installation should succeed"

if grep -q "$(sed -n "s/^APP_KEY=//p" "$work/school.env")" "$env"; then fail "the new server should have its own secrets"; fi

echo "10. Files in S3 are not shared with a trial server"
gadia backup --to "$work/s3" --yes || fail "the backup should succeed"
echo STORAGE_DISK=s3 >>"$env"
gadia backup || fail "the backup should succeed"
RESTIC_PASSWORD=$(sed -n 's/^RESTIC_PASSWORD=//p' "$GADIA_DIR/backup.env")
destroy
refused "S3" restore --from "$work/s3" --yes

echo "Everything works."
