#!/usr/bin/env bash
# Moves a school from Compose to Kubernetes, and back.
# Usage: tests/helm-move.sh [image], with the cluster of tests/helm-cluster.sh
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
compose_sql() { sql "$1"; }
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/helm-common.sh"
export GADIA_LOCAL_PORT=20333 GADIA_HTTP_PORT=20080 GADIA_HTTPS_PORT=20443
gadia() { "$root/cli/gadia" "$@" >"$work/out" 2>&1; }
ns=move-$$

# On both networks: the one of the cluster, and the one of the tools of Compose
docker run -d --name "$GADIA_PROJECT-s3" -e AWS_ACCESS_KEY_ID=access-key-id -e AWS_SECRET_ACCESS_KEY=s3-very-secret \
  -e S3_BUCKET=backups chrislusf/seaweedfs:4.59 mini -dir=/data >/dev/null
docker network connect kind "$GADIA_PROJECT-s3"
address() { docker inspect "$GADIA_PROJECT-s3" --format "{{(index .NetworkSettings.Networks \"$1\").IPAddress}}"; }
outside=s3:http://$(address bridge):8333/backups/gadia
inside=s3:http://$(address kind):8333/backups/gadia
export AWS_ACCESS_KEY_ID=access-key-id AWS_SECRET_ACCESS_KEY=s3-very-secret

echo "1. A school leaves Compose"
gadia install --yes --image "$image" --domain "$domain" --https proxy || fail "the installation should succeed"
compose_sql "create table proof as select 'kept' as value"
in_files 'mkdir -p files/a; echo kept >files/a/proof'
gadia backup --to "$outside" --yes || fail "the backup should succeed"
key=$(sed -n 's/^RESTIC_PASSWORD=//p' "$GADIA_DIR/backup.env")
server=$(sed -n 's/^GADIA_SERVER=//p' "$GADIA_DIR/backup.env")
options=(--set networkPolicy.egressPorts="{8333}" --set backup.secretName=backup --set restore.snapshot=latest --set "backup.replaces=$server")

# refused_restore <expected message>: and the database keeps its content. The
# log of a container that has just restarted is empty: the former one is read too.
refused_restore() {
  if deploy "$ns" "${options[@]}" --timeout 20s; then fail "the restoration should be refused"; fi
  for step in check files load; do
    kubectl -n "$ns" logs -l app.kubernetes.io/component=app -c "restore-$step" 2>/dev/null || true
    kubectl -n "$ns" logs -l app.kubernetes.io/component=app -c "restore-$step" --previous 2>/dev/null || true
  done >"$work/out"
  grep -q "$1" "$work/out" || fail "the message should mention: $1"
}

echo "2. Refused: other secrets, then a database already used"
new_instance "$ns"
backup_secret "$ns" "$inside" "$key"
refused_restore "secrets"
[ "$(db "$ns" "select count(*) from pg_tables where schemaname = 'public'")" = 0 ] || fail "nothing should be loaded"
helm -n "$ns" uninstall gadia --wait >/dev/null
kubectl -n "$ns" delete secret gadia >/dev/null
grep -vE '^(APP_KEY|MFA_KEY)' "$work/$ns.env" >"$work/other" || true
{ grep -E '^(APP_KEY|MFA_KEY)' "$env"; cat "$work/other"; } >"$work/$ns.env"
kubectl -n "$ns" create secret generic gadia --from-env-file="$work/$ns.env" >/dev/null
db "$ns" "create table mine (); alter table mine owner to \"$ns\""
refused_restore "déjà des données"
[ "$(db "$ns" "select string_agg(tablename, ',') from pg_tables where schemaname = 'public'")" = mine ] || fail "the database should not change"
db "$ns" "drop table mine"
helm -n "$ns" uninstall gadia --wait >/dev/null

echo "3. Killed while the data is being loaded, then restored"
deploy "$ns" "${options[@]}" --timeout 1s || true
for _ in $(seq 1 200); do
  if [[ $(kubectl -n "$ns" logs -l app.kubernetes.io/component=app -c restore-files 2>/dev/null) = *Lecture* ]]; then break; fi
  sleep 0.1
done
kubectl -n "$ns" delete pod -l app.kubernetes.io/component=app --grace-period=0 --force >/dev/null 2>&1
begin=$SECONDS
deploy "$ns" "${options[@]}" || fail "the restoration should succeed"
echo "   restored in $((SECONDS - begin))s"
[[ $(web "$ns" /api/health/ready) = "200 "* ]] || fail "Gadia should be ready"
[ "$(db "$ns" "select value from proof")" = kept ] || fail "the data should be there"
[ "$(kubectl -n "$ns" exec deploy/gadia -c web -- cat /data/files/a/proof)" = kept ] || fail "the files should be there"
[ "$(kubectl -n "$ns" exec deploy/gadia -c web -- printenv MFA_KEY_BASE64)" = "$(sed -n 's/^MFA_KEY_BASE64=//p' "$env")" ] || fail "the secrets should be the same"
[ "$(kubectl -n "$ns" exec deploy/gadia -c web -- ls -A /data)" = files ] || fail "the files should be in place"

echo "4. A new start does not load it again"
db "$ns" "update proof set value = 'written on Kubernetes'"
kubectl -n "$ns" exec deploy/gadia -c web -- sh -c 'echo new >/data/files/a/new'
kubectl -n "$ns" delete pod -l app.kubernetes.io/component=app >/dev/null
kubectl -n "$ns" rollout status deployment gadia --timeout 90s >/dev/null
[ "$(db "$ns" "select value from proof")" = "written on Kubernetes" ] || fail "the new data should be kept"
[ "$(kubectl -n "$ns" exec deploy/gadia -c web -- cat /data/files/a/new)" = new ] || fail "the new file should be kept"

echo "5. Kubernetes takes over the backups, and the former server stops"
back_up "$ns" || fail "the backup should succeed"
if gadia backup; then fail "the former server should be refused"; fi

echo "6. Back to Compose, on another server"
docker ps -aq --filter "label=com.docker.compose.project=$GADIA_PROJECT" | xargs docker rm -fv >/dev/null
docker volume ls -q --filter "name=^${GADIA_PROJECT}_" | xargs docker volume rm >/dev/null
rm -rf "$GADIA_DIR"
RESTIC_PASSWORD=$key gadia restore --from "$outside" --yes --replace || fail "the restoration should succeed"
[ "$(compose_sql "select value from proof")" = "written on Kubernetes" ] || fail "the data should be there"
[ "$(in_files 'cat files/a/new')" = new ] || fail "the files should be there"
"$GADIA_DIR/bin/gadia" status >"$work/out" 2>&1 || true
grep -q "$domain" "$work/out" || fail "the address should be the same"

echo "OK"
