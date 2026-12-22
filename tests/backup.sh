#!/usr/bin/env bash
# Backs up an installation to each kind of destination, and interrupts it.
# Usage: tests/backup.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_LOCAL_PORT=43333
backup_env=$GADIA_DIR/backup.env
state=$GADIA_DIR/backup.state

# Records the arguments given to Docker. SLOW=1 freezes a backup being sent.
docker_path=$(command -v docker)
mkdir "$work/bin"
cat >"$work/bin/docker" <<END
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$work/arguments"
case "\${SLOW:-} \$*" in "1 run "*"net.gadia.tool="*" backup "*) touch "$work/sending" && sleep 60 ;; esac
if [ -n "\${FAIL_CHECK:-}" ]; then
  case "\$*" in *" check --read-data"*) touch "$work/unreachable" && exit 1 ;; esac
  case "\$*" in *" cat config "*) if [ -e "$work/unreachable" ]; then exit 1; fi ;; esac
fi
exec "$docker_path" "\$@"
END
chmod +x "$work/bin/docker"
gadia() { PATH="$work/bin:$PATH" "$root/cli/gadia" "$@" >"$work/out" 2>&1; }

value() { sed -n "s/^$1=//p" "$backup_env"; }
snapshots() { restic_in "$1" snapshots --json --tag gadia | grep -o '"short_id"' | wc -l | tr -d ' '; }
locks() { docker run --rm -v "$work/one:/repo" --entrypoint ls "$restic" /repo/locks; }
size() { docker run --rm -v "$1:/repo" --entrypoint du "$restic" -sk /repo | cut -f1; }

gadia install --yes --image "$image" --domain "$domain" --https proxy || fail "the installation should succeed"
grep -q "gadia backup --to" "$work/out" || fail "install should say how to back up"
sql "create table proof as select g as id, md5(g::text) as value from generate_series(1, 20000) g"
in_files 'mkdir -p files/files; echo "the content" >files/files/proof; chmod 600 files/files/proof'

echo "1. Bad destinations are refused, and nothing is written"
refused "aucune destination" backup
refused "destination" backup --to relative/folder --yes
refused "destination" backup --to ftp://example.com/folder --yes
refused "$GADIA_DIR" backup --to "$GADIA_DIR/backups" --yes
refused "injoignable" backup --to sftp:backup@127.0.0.1:/backups/gadia --yes
AWS_ACCESS_KEY_ID='' refused "AWS_ACCESS_KEY_ID" backup --to s3:https://127.0.0.1:9/backups --yes
[ ! -e "$backup_env" ] || fail "nothing should be written"

echo "2. A folder"
gadia backup --to "$work/one" --yes || fail "the backup should succeed"
[ "$(mode "$backup_env")" = 600 ] || fail "backup.env should be private"
password=$(value RESTIC_PASSWORD)
[[ $password =~ ^([A-HJ-NP-Z2-9]{4}-){7}[A-HJ-NP-Z2-9]{4}$ ]] || fail "the key has an unexpected form"
if grep -q "$password" "$work/out"; then fail "--yes should not show the key"; fi
[ "$(snapshots "$work/one")" = 1 ] || fail "there should be one backup"
grep -q '^success=[0-9]' "$state" || fail "the success should be recorded"
restic_in "$work/one" ls latest >"$work/content"
for path in database.dump manifest.json config/gadia.env data/files/files/proof; do
  grep -q "^/backup/$path$" "$work/content" || fail "the backup should contain $path"
done
if grep -q 'backup\.env' "$work/content"; then fail "the backup should not contain its own key"; fi
restic_in "$work/one" dump latest /backup/manifest.json >"$work/manifest"
docker run --rm -i --entrypoint node "$image" -e '
  const m = JSON.parse(require("node:fs").readFileSync(0, "utf8"))
  const ok = m.format === 1 && m.version && m.image === process.argv[1] && m.postgres >= 18 && Date.parse(m.createdAt) &&
    m.storage === "local" && /^[0-9a-f]{64}$/.test(m.database.sha256) && m.database.bytes > 0
  process.exit(ok ? 0 : 1)' "$image" <"$work/manifest" || fail "the manifest is wrong: $(cat "$work/manifest")"
for service in web worker; do
  docker exec "$GADIA_PROJECT-$service-1" env >"$work/environment"
  if grep -qE 'RESTIC|BACKUP' "$work/environment"; then fail "$service should not know the key"; fi
done

echo "3. A second backup only sends the changes"
before=$(size "$work/one")
gadia backup || fail "the second backup should succeed"
[ $(($(size "$work/one") - before)) -lt 1024 ] || fail "the second backup should be small"
gadia backup --list || fail "the backups should be listed"
[ "$(grep -cE '[0-9]{2}/[0-9]{2}/20[0-9]{2}.* Mo' "$work/out")" = 2 ] || fail "two backups should be listed"

echo "4. The destination of another installation is refused"
restic_in "$work/one" snapshots >/dev/null
sed -i.bak 's/^RESTIC_PASSWORD=.*/RESTIC_PASSWORD=another-key/' "$backup_env"
before=$(docker run --rm -v "$work/one:/repo" --entrypoint sh "$restic" -c 'find /repo -type f | sort | xargs sha256sum | sha256sum')
refused "autre installation" backup --to "$work/one" --yes
[ "$before" = "$(docker run --rm -v "$work/one:/repo" --entrypoint sh "$restic" -c 'find /repo -type f | sort | xargs sha256sum | sha256sum')" ] ||
  fail "the destination should not change"
mv "$backup_env.bak" "$backup_env"

echo "5. A folder that disappeared is not created again"
mv "$work/one" "$work/away"
refused "introuvable" backup
[ ! -e "$work/one" ] || fail "the folder should not be created"
grep -q '^error=.*introuvable' "$state" || fail "the failure should be recorded"
mkdir "$work/one"
refused "vide" backup
rmdir "$work/one"
mv "$work/away" "$work/one"

echo "6. An unreadable database, a full disk"
docker stop "$GADIA_PROJECT-db-1" >/dev/null
refused "base de données" backup
gadia start || fail "start"
printf '#!/bin/sh\necho header\necho "disk 100 90 10 90%% /"\n' >"$work/bin/df"
chmod +x "$work/bin/df"
refused "place" backup
rm "$work/bin/df"
[ "$(snapshots "$work/one")" = 2 ] || fail "a failure should not leave a backup"

echo "7. A backup cut short does not block the next one"
rm -f "$work/sending"
SLOW=1 PATH="$work/bin:$PATH" "$root/cli/gadia" backup >"$work/out" 2>&1 &
pid=$!
for _ in $(seq 1 100); do [ ! -e "$work/sending" ] || break; sleep 0.2; done
[ -e "$work/sending" ] || fail "the backup should have started"
refused "autre opération" backup
gadia backup --list || fail "the backups can be listed during a backup"
{ kill -9 $pid && wait $pid; } 2>/dev/null || true
# As left by a machine that was switched off while it was sending
server=$(value GADIA_SERVER)
docker run -d --label "net.gadia.tool=$GADIA_PROJECT" --hostname "$server" --network none -e RESTIC_PASSWORD="$password" \
  -e RESTIC_REPOSITORY=/repo -v "$work/one:/repo" --entrypoint sh "$restic" \
  -c 'sleep 60 | restic backup --no-cache --stdin' >/dev/null
for _ in $(seq 1 30); do [ -z "$(locks)" ] || break; sleep 0.2; done
[ -n "$(locks)" ] || fail "there should be a lock"
gadia backup || fail "the next backup should succeed"
[ "$(snapshots "$work/one")" = 3 ] || fail "there should be three backups"
[ -z "$(locks)" ] || fail "no lock should be left"

echo "8. Old backups are removed: 7 days, 4 weeks, 12 months"
for days in $(seq 1 20) 45 75 105 500 900; do
  time=$(date -u -d "-$days days" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -u -v-"${days}"d '+%Y-%m-%d %H:%M:%S')
  echo "restic backup --no-cache -q --tag gadia --host other --time '$time' /etc/hostname"
done >"$work/old.sh"
docker run --rm -i --network none -e RESTIC_PASSWORD="$password" -e RESTIC_REPOSITORY=/repo -v "$work/one:/repo" \
  --entrypoint sh "$restic" -e <"$work/old.sh"
sed -i.bak 's/^check=.*/check=1/' "$state"
gadia backup || fail "the backup should succeed"
kept=$(snapshots "$work/one")
[[ $kept =~ ^(1[1-9]|20)$ ]] || fail "about 17 backups should be kept, not $kept"
[ "$(sed -n 's/^check=//p' "$state")" -gt 1 ] || fail "the backups should be checked each week"

echo "9. A damaged destination is reported"
docker run --rm -v "$work/one:/repo" --entrypoint sh "$restic" -c '
  mkdir /tmp/good; cp -a /repo/data /tmp/good
  for f in $(find /repo/data -type f); do chmod 600 $f; dd if=/dev/zero of=$f bs=1 count=64 conv=notrunc 2>/dev/null; done
  mkdir /repo/good; cp -a /tmp/good/data /repo/good'
sed -i.bak 's/^check=.*/check=1/' "$state"
refused "abîmé" backup
grep -q '^error=.*abîmé' "$state" || fail "the damage should be recorded"
# One damaged file is easily missed by a partial check
docker run --rm -v "$work/one:/repo" --entrypoint sh "$restic" -c '
  bad=$(cd /repo/good/data && find . -type f | head -1)
  cp -a /repo/data/$bad /tmp/bad; cp -a /repo/good/data /repo/; cp -a /tmp/bad /repo/data/$bad; rm -r /repo/good'
for _ in 1 2 3; do
  sed -i.bak 's/^check=.*/check=1/' "$state"
  refused "abîmé" backup
  refused "abîmé" backup
done
refused "abîmé" backup --check
mv "$work/one" "$work/away"
refused "introuvable" backup --check
mv "$work/away" "$work/one"
# The destination disappears while it is being read
FAIL_CHECK=1 refused "pas terminé" backup --check
if grep -q "bon état" "$work/out"; then fail "an unfinished check proves nothing"; fi
grep -q '^damaged=' "$state" || fail "the damage should still be known"
gadia backup --to "$work/fresh" --yes || fail "a new destination should work"
gadia backup --check || fail "the new destination should be sound"
grep -q '^error=' "$state" && fail "the damage should be forgotten"

echo "10. Another server took over the destination"
sed -i.bak 's/^GADIA_SERVER=.*/GADIA_SERVER=gadia-other/' "$backup_env"
before=$(snapshots "$work/fresh")
refused "autre serveur" backup
[ "$(snapshots "$work/fresh")" = "$before" ] || fail "nothing should be added or removed"
grep -q '^error=.*autre serveur' "$state" || fail "the refusal should be recorded"
gadia backup --to "$work/fresh" --yes || fail "the command should take it over"
mv "$backup_env.bak" "$backup_env"
refused "autre serveur" backup

echo "11. No secret is shown or given as an argument"
printf '%s\n' "$password" >"$work/secrets"
if grep -qFf "$work/secrets" "$work/arguments"; then fail "a secret was given as an argument"; fi
if grep -qFf "$work/secrets" "$work/all"; then fail "a secret was shown"; fi
sleep 2 # Docker removes them a little after their end
[ -z "$(docker ps -aq --filter "label=net.gadia.tool=$GADIA_PROJECT")" ] || fail "no container should be left"

echo "Everything works."
