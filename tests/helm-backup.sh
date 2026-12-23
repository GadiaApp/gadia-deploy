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
snapshots() { restic_reader "$ns" snapshots --json --tag gadia | jq length; }

new_instance "$ns"
backup_secret "$ns" "$repository"
deploy "$ns" "${options[@]}" || fail "the installation should succeed"
db "$ns" "create table proof as select 'kept' as value; alter table proof owner to \"$ns\""
kubectl -n "$ns" exec deploy/gadia -c web -- sh -c 'mkdir -p /data/files/a; echo kept >/data/files/a/proof'

echo "1. The first backup, in the format of Compose"
[ "$(kubectl -n "$ns" get cronjob gadia-backup -o jsonpath='{.spec.schedule} {.spec.timeZone} {.spec.concurrencyPolicy}')" = "30 2 * * * Europe/Paris Forbid" ] || fail "it should run every night"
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

echo "3. Failures are reported, and leave the former backups"
backup_secret "$ns" "$repository" other-key
if back_up "$ns"; then fail "another key should be refused"; fi
grep -q "clé de récupération" "$work/out" || fail "the message should mention the key"
backup_secret "$ns" s3:http://nowhere.services.svc.cluster.local:8333/backups/x
if back_up "$ns"; then fail "an absent destination should be reported"; fi
grep -q "injoignable" "$work/out" || fail "the message should mention the destination"
backup_secret "$ns" "$repository"
admin_sql "alter role \"$ns\" nologin"
if back_up "$ns"; then fail "the missing database should be reported"; fi
admin_sql "alter role \"$ns\" login"
[ "$(snapshots)" = 2 ] || fail "the former backups should remain"

echo "4. A backup that is cut short does not block the next one"
kubectl -n "$ns" exec deploy/gadia -c web -- sh -c 'head -c 300000000 /dev/urandom >/data/files/large'
kubectl -n "$ns" create job cut --from=cronjob/gadia-backup >/dev/null
for _ in $(seq 1 100); do
  if kubectl -n "$ns" logs job/cut -c send 2>/dev/null | grep -q "Envoi"; then break; fi
  sleep 0.2
done
kubectl -n "$ns" delete job cut --grace-period=1 >/dev/null
kubectl -n "$ns" exec deploy/gadia -c web -- rm /data/files/large
back_up "$ns" || fail "the next backup should succeed"
[ "$(snapshots)" = 3 ] || fail "only the complete ones should count"

echo "5. Another server took over the destination"
restic_reader "$ns" version >/dev/null
kubectl -n "$ns" exec reader -- restic --no-cache backup -q --host gadia --tag "gadia,server=other,version=1" /etc/hostname
if back_up "$ns"; then fail "the backup should be refused"; fi
grep -q "other" "$work/out" || fail "the message should name the other server"
deploy "$ns" "${options[@]}" --set backup.replaces=other || fail "the update should succeed"
back_up "$ns" || fail "the replacement should be accepted"

echo "6. No secret is shown"
while IFS='=' read -r name value; do
  case "$name" in *KEY* | DB_PASSWORD) if grep -qF "$value" "$work/all"; then fail "$name is shown"; fi ;; esac
done <"$work/$ns.env"
if grep -qE 'recovery-key|s3-very-secret' "$work/all"; then fail "a secret of the backups is shown"; fi

echo "OK"
