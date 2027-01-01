#!/usr/bin/env bash
# Backs up an instance on Kubernetes.
# Usage: tests/helm-backup.sh [image], with the cluster of tests/helm-cluster.sh
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/helm-common.sh"
ns=backup-$$
repository=s3:http://s3.services.svc.cluster.local:8333/backups/$ns
options=(--set networkPolicy.egressPorts="{8333}" --set backup.secretName=backup)
# script <image> <script> <stub>: runs a script of the chart alone, where "restic"
# or "psql" is replaced by the given commands
script() {
  mkdir -p "$work/stub/bin" "$work/stub/work" "$work/stub/backup"
  printf '#!/bin/sh\n%s\n' "$3" >"$work/stub/bin/restic"
  cp "$work/stub/bin/restic" "$work/stub/bin/psql"
  chmod -R a+rwx "$work/stub"
  echo new >"$work/stub/work/state"
  echo 18 >"$work/stub/work/postgres"
  echo 1 >"$work/stub/work/version"
  touch "$work/stub/backup/database.dump"
  docker run --rm --network none -u 1000 -e SERVER=me -e REPLACES= -e IMAGE=x -e STORAGE=s3 -e SNAPSHOT=latest -e PATH=/stub:/usr/lib/postgresql/18/bin:/usr/local/bin:/usr/bin:/bin \
    -v "$chart/files:/scripts:ro" -v "$work/stub/bin:/stub:ro" -v "$work/stub/work:/work" -v "$work/stub/backup:/backup" \
    --entrypoint sh "$(sed -n "s/^  $1: //p" "$chart/values.yaml")" "/scripts/$2" >"$work/out" 2>&1
}
snapshots() { restic_reader "$ns" snapshots --json --tag gadia | jq length; }

echo "0. Rare failures, without the cluster"
# shellcheck disable=SC2016 # run by the stubs
{
if script restic send.sh 'case "$1" in cat) exit 0 ;; snapshots) echo "Fatal: broken" >&2; exit 1 ;; *) echo "used: $*" >>/work/used ;; esac'; then fail "unreadable backups should stop the script"; fi
[ ! -e "$work/stub/work/used" ] || fail "nothing should be written in the destination of another server"
script postgres restore-load.sh 'case "$*" in *shobj_description*) echo gadia-restore:latest ;; *) exit 9 ;; esac' || fail "a database already loaded should be accepted"
}

new_instance "$ns"
backup_secret "$ns" "$repository"
deploy "$ns" "${options[@]}" || fail "the installation should succeed"
db "$ns" "create table proof as select 'kept' as value; alter table proof owner to \"$ns\""
kubectl -n "$ns" exec deploy/gadia -c web -- sh -c 'mkdir -p /data/files/a; echo kept >/data/files/a/proof'
kubectl -n "$ns" exec deploy/gadia -c web -- node /app/ace.js admin:create --first-name=Jade --last-name=Brun >"$work/out" 2>&1 ||
  fail "an administrator should be created"
grep -q "Login: jade.brun" "$work/out" || fail "the login should be shown"
db "$ns" "insert into password_resets (token_hash, account_id, expires_at, created_at) select 'proof', id, now() + interval '1 day', now() from accounts"

echo "1. The first backup, in the format of Compose"
[ "$(kubectl -n "$ns" get cronjob gadia-backup -o jsonpath='{.spec.schedule} {.spec.timeZone} {.spec.concurrencyPolicy}')" = "30 3,7,9,11,13,15,17,19 * * * Europe/Paris Forbid" ] || fail "it should run every night and during the day"
back_up "$ns" || fail "the backup should succeed"
restic_reader "$ns" ls latest --tag gadia >"$work/list"
for path in /backup/database.dump /backup/config/gadia.env /backup/manifest.json /backup/data/files/a/proof; do
  grep -qx "$path" "$work/list" || fail "the backup should hold $path"
done
restic_reader "$ns" dump latest --tag gadia /backup/manifest.json >"$work/manifest"
[ "$(jq -r '"\(.format) \(.postgres) \(.storage) \(.image)"' "$work/manifest")" = "1 18 local $image" ] || { cat "$work/manifest"; fail "unexpected manifest"; }
[ "$(restic_reader "$ns" dump latest --tag gadia /backup/database.dump | (sha256sum 2>/dev/null || shasum -a 256) | cut -d' ' -f1)" = "$(jq -r .database.sha256 "$work/manifest")" ] ||
  fail "the hash should be the one of the database"
restic_reader "$ns" dump latest --tag gadia /backup/config/gadia.env >"$work/settings"
for line in GADIA_DOMAIN=ecole.example.com GADIA_HTTPS=auto "GADIA_IMAGE=$image" STORAGE_DISK=local "$(grep '^APP_KEY=' "$work/$ns.env")"; do
  grep -qxF "$line" "$work/settings" || fail "the settings should hold ${line%%=*}"
done
if grep -qE '^DB_(HOST|USER|SSL)' "$work/settings"; then fail "the address of this database should not be there"; fi

echo "2. The next one"
back_up "$ns" || fail "the backup should succeed"
[ "$(snapshots)" = 2 ] || fail "there should be two backups"

echo "3. A database that is not restored yet is not backed up"
db "$ns" "alter table adonis_schema rename to absent"
# /api/health/ready creates this table again, empty
db "$ns" "create table if not exists adonis_schema (like absent); alter table adonis_schema owner to \"$ns\""
if back_up "$ns"; then fail "the backup should be refused"; fi
grep -q "restauration" "$work/out" || fail "the message should tell why"
db "$ns" "drop table adonis_schema; alter table absent rename to adonis_schema"
[ "$(snapshots)" = 2 ] || fail "it should not count as a backup"

echo "4. Failures are reported, and leave the former backups"
backup_secret "$ns" "$repository" OTHER-KEY
if back_up "$ns"; then fail "another key should be refused"; fi
grep -q "clé de récupération" "$work/out" || fail "the message should mention the key"
backup_secret "$ns" "$repository-new" 6a2f491c8d
if back_up "$ns"; then fail "a key that Compose would change should be refused"; fi
grep -q "forme" "$work/out" || fail "the message should mention the form of the key"
backup_secret "$ns" s3:http://nowhere.services.svc.cluster.local:8333/backups/x
if back_up "$ns"; then fail "an absent destination should be reported"; fi
grep -q "injoignable" "$work/out" || fail "the message should mention the destination"
backup_secret "$ns" "$repository"
admin_sql "alter role \"$ns\" nologin"
if back_up "$ns"; then fail "the missing database should be reported"; fi
admin_sql "alter role \"$ns\" login"
[ "$(snapshots)" = 2 ] || fail "the former backups should remain"

echo "5. A backup that is cut short does not block the next one"
kubectl -n "$ns" exec deploy/gadia -c web -- sh -c 'head -c 300000000 /dev/urandom >/data/files/large'
complete=2
cut=false
# On a fast machine, the backup may end before the order to stop: it then counts
for _ in 1 2 3 4 5; do
  kubectl -n "$ns" create job cut --from=cronjob/gadia-backup >/dev/null
  for _ in $(seq 1 100); do
    if [[ $(kubectl -n "$ns" logs job/cut -c send 2>/dev/null) = *Envoi* ]]; then break; fi
    sleep 0.2
  done
  kubectl -n "$ns" delete job cut --cascade=foreground --timeout 90s >/dev/null
  after=$(snapshots)
  if [ "$after" = "$complete" ]; then cut=true && break; fi
  complete=$after
done
[ "$cut" = true ] || fail "the backup should have been cut short"
kubectl -n "$ns" exec deploy/gadia -c web -- rm /data/files/large
back_up "$ns" || fail "the next backup should succeed"
[ "$(snapshots)" = $((complete + 1)) ] || fail "only the complete ones should count"

echo "6. Another server took over the destination"
restic_reader "$ns" version >/dev/null
kubectl -n "$ns" exec reader -- restic --no-cache backup -q --host gadia --tag "gadia,server=other,version=1" /etc/hostname
if back_up "$ns"; then fail "the backup should be refused"; fi
grep -q "other" "$work/out" || fail "the message should name the other server"
deploy "$ns" "${options[@]}" --set backup.replaces=other || fail "the update should succeed"
back_up "$ns" || fail "the replacement should be accepted"

echo "7. The way back: a chosen backup, in a new database and a new volume"
kubectl -n "$ns" exec deploy/gadia -c web -- touch /data/.restoring
db "$ns" "update proof set value = 'broken'"
kubectl -n "$ns" delete pod -l app.kubernetes.io/component=app >/dev/null
kubectl -n "$ns" rollout status deployment gadia --timeout 90s >/dev/null
[ "$(kubectl -n "$ns" exec deploy/gadia -c web -- ls -A /data)" = files ] || fail "an old mark should not let a restoration remove the files"
back_up "$ns" || fail "the backup should succeed"
id=$(restic_reader "$ns" snapshots --json --tag gadia | jq -r '.[1].short_id')
helm -n "$ns" uninstall gadia --wait >/dev/null
admin_sql "create database \"$ns-2\" owner \"$ns\""
kubectl -n "$ns" create -f - >/dev/null <<END
apiVersion: v1
kind: PersistentVolumeClaim
metadata: { name: second }
spec: { accessModes: [ReadWriteOnce], resources: { requests: { storage: 1Gi } } }
END
kubectl -n "$ns" patch secret gadia -p "{\"stringData\":{\"DB_DATABASE\":\"$ns-2\"}}" >/dev/null
deploy "$ns" "${options[@]}" --set storage.existingClaim=second --set-string "restore.snapshot=$id" || fail "the chosen backup should be restored"
[ "$(admin_sql "select value from proof" "$ns-2")" = kept ] || fail "the data should be the one of the chosen backup"
[ "$(admin_sql "select (select count(*) from accounts) || ' ' || (select count(*) from password_resets)" "$ns-2")" = "1 0" ] ||
  fail "the accounts should be kept, without the links already sent"
[ "$(kubectl -n "$ns" exec deploy/gadia -c web -- cat /data/files/a/proof)" = kept ] || fail "the files should be there"

echo "8. No secret is shown"
while IFS='=' read -r name value; do
  case "$name" in *KEY* | DB_PASSWORD) if grep -qF "$value" "$work/all"; then fail "$name is shown"; fi ;; esac
done <"$work/$ns.env"
if grep -qE "$recovery_key|s3-very-secret" "$work/all"; then fail "a secret of the backups is shown"; fi

echo "OK"
