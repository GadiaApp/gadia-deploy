#!/usr/bin/env bash
# Installs the chart, updates it and breaks it.
# Usage: tests/helm.sh [image], with the cluster of tests/helm-cluster.sh
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/helm-common.sh"
ns=school-$$
services=(--set networkPolicy.egressPorts="{8333}")

echo "1. Bad values are refused, and nothing is sent"
helm lint "$chart" --set domain=ecole.example.com --set secretName=gadia >"$work/out" 2>&1 || fail "the chart should be valid"
[ "$(sed -n 's/^appVersion: "\(.*\)"/\1/p' "$chart/Chart.yaml")" = "$(sed -n 's/.*"version": "\(.*\)".*/\1/p' "$root/versions.json")" ] ||
  fail "the chart should be for this version of Gadia"
for name in postgres restic; do
  used=$(sed -n "s/^  $name: //p" "$chart/values.yaml")
  grep -rqF "$used" "$root/compose/compose.yml" "$root/cli/backup.sh" || fail "$name should be the same as with Compose"
done
good=(--set domain=ecole.example.com --set secretName=gadia)
for bad in "domain=" "domain=https://ecole.example.com" "secretName=" "storage.disk=ftp" "route.type=other" "unknown=1" "route.type=gateway" "route.type=gateway,route.gateway.name=web,route.gateway.namespace=gateways" "storage.disk=s3" "env.DB_HOST=other"; do
  if helm template gadia "$chart" "${good[@]}" --set "$bad" >"$work/out" 2>&1; then fail "\"$bad\" should be refused"; fi
  name=${bad#env.}
  grep -q "${name%%[.=]*}" "$work/out" || fail "the message should name the value of $bad"
done

echo "2. An installation in a restricted namespace, with a database in TLS"
new_instance "$ns"
begin=$SECONDS
deploy "$ns" "${services[@]}" || fail "the installation should succeed"
if grep -qi "warning" "$work/out"; then fail "the namespace should accept the pods"; fi
echo "   ready in $((SECONDS - begin))s"
[[ $(web "$ns" /api/health/ready) = "200 "* ]] || fail "Gadia should be ready"
[[ $(web "$ns" /) = "200 "*"<html"* ]] || fail "the page should be served"
[ "$(admin_sql "select bool_and(ssl) from pg_stat_ssl join pg_stat_activity using (pid) where usename = '$ns'")" = t ] || fail "the connections should be encrypted"
kubectl -n "$ns" get all,configmap,networkpolicy,pvc -o yaml >"$work/objects"
helm -n "$ns" get all gadia >>"$work/objects"
while IFS='=' read -r _ value; do
  if [ ${#value} -gt 20 ] && [[ $value != database.* ]] && grep -qF "$value" "$work/objects"; then fail "a secret is shown"; fi
done <"$work/$ns.env"

echo "3. The network only allows what is needed"
kubectl -n "$ns" run stranger --image="$image" --image-pull-policy=IfNotPresent --restart=Never \
  --overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":1000,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"stranger","image":"'"$image"'","command":["sleep","600"],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}' >/dev/null
kubectl -n "$ns" wait --for=condition=Ready pod/stranger --timeout 30s >/dev/null
# reach <pod> <host> <port>
reach() {
  kubectl -n "$ns" exec "$1" -- node -e '
    const socket = require("node:net").connect(+process.argv[2], process.argv[1])
    socket.setTimeout(3000, () => { console.log("blocked"); process.exit() })
    socket.on("connect", () => { console.log("open"); process.exit() }).on("error", (e) => { console.log(e.code); process.exit() })' "$2" "$3" 2>/dev/null
}
[ "$(reach stranger database.services.svc.cluster.local 5432)" = open ] || fail "the stranger should have a network"
[ "$(reach stranger gadia 80)" = blocked ] || fail "a stranger should not reach Gadia"
[ "$(reach deploy/gadia database.services.svc.cluster.local 5432)" = open ] || fail "Gadia should reach its database"
kubectl -n services expose deployment s3 --name "other-$$" --port 9999 --target-port 9333 >/dev/null
[ "$(reach deploy/gadia "other-$$.services.svc.cluster.local" 9999)" = blocked ] || fail "Gadia should not reach another service"
kubectl -n services delete service "other-$$" >/dev/null
[ "$(kubectl -n "$ns" exec deploy/gadia -c web -- sh -c 'ls /var/run/secrets/kubernetes.io 2>/dev/null; id -u; touch /app/x 2>/dev/null || echo read-only' | tr '\n' ' ')" = "1000 read-only " ] ||
  fail "the pod should have no privilege"

echo "4. Files survive the pod"
kubectl -n "$ns" exec deploy/gadia -c web -- sh -c 'echo kept >/data/files/kept'
kubectl -n "$ns" delete pod -l app.kubernetes.io/component=app >/dev/null
kubectl -n "$ns" rollout status deployment gadia --timeout 60s >/dev/null
[ "$(kubectl -n "$ns" exec deploy/gadia -c web -- cat /data/files/kept)" = kept ] || fail "the file should remain"

echo "5. The former version is entirely stopped before the migration"
mkdir "$work/next"
cat >"$work/next/migration.js" <<'END'
import { BaseSchema } from '@adonisjs/lucid/schema'
export default class extends BaseSchema {
  async up() {
    this.schema.raw('create table seen as select 1')
    this.schema.raw('select pg_sleep(8)')
  }
}
END
build() {
  printf 'FROM %s\n%s\nENV APP_VERSION=0.2.0\n' "$image" "$2" | docker build -q -t "$1" -f - "$work/next" >/dev/null
  docker save "$1" | docker exec -i "${GADIA_CLUSTER:-gadia-test}-control-plane" ctr --namespace k8s.io images import --digests --snapshotter overlayfs - >/dev/null
  docker rmi "$1" >/dev/null
}
build "gadia-next:v$$" 'COPY migration.js /app/database/migrations/2999000000000_slow.js'
(
  while [ ! -e "$work/done" ]; do
    # Pods with a container that still runs: a stopped one stays listed for an instant
    kubectl -n "$ns" get pods -l app.kubernetes.io/component=app -o json 2>/dev/null |
      jq -c '[.items[] | select([.status.initContainerStatuses[]?, .status.containerStatuses[]?] | any(.state.running)) | .metadata.name]' >>"$work/pods" || true
    sleep 0.3
  done
) &
deploy "$ns" "${services[@]}" --set image.repository=gadia-next --set image.tag=v$$ || { touch "$work/done"; fail "the update should succeed"; }
touch "$work/done"
wait
[ "$(sort -u "$work/pods" | grep -c '^\["')" -ge 2 ] || fail "both versions should have been seen"
if grep -q , "$work/pods"; then sort "$work/pods" | uniq -c; fail "two versions should never run at the same time"; fi
[ "$(db "$ns" 'select count(*) from seen')" = 1 ] || fail "the migration should have run"
[[ $(web "$ns" /api/health/ready) = "200 "* ]] || fail "the new version should be ready"

next=(--set image.repository=gadia-next --set image.tag=v$$)
echo "6. The routes are accepted"
deploy "$ns" "${services[@]}" "${next[@]}" --set route.type=gateway --set route.gateway.name=web --set route.gateway.namespace=gateways --set route.gateway.sectionName=https || fail "the route should be accepted"
[ "$(kubectl -n "$ns" get httproute gadia -o jsonpath='{.spec.hostnames[0]} {.spec.rules[0].backendRefs[0].name} {.spec.parentRefs[0].namespace} {.spec.parentRefs[0].sectionName}')" = "ecole.example.com gadia gateways https" ] ||
  fail "the route should exist"
deploy "$ns" "${services[@]}" "${next[@]}" --set route.type=ingress --set route.ingress.className=nginx --set route.ingress.tlsSecretName=tls --set route.ingress.namespace=ingress || fail "the route should be accepted"
[ "$(kubectl -n "$ns" get ingress gadia -o jsonpath='{.spec.rules[0].host} {.spec.tls[0].secretName}')" = "ecole.example.com tls" ] || fail "the ingress should exist"
if kubectl -n "$ns" get httproute gadia >/dev/null 2>&1; then fail "the former route should be removed"; fi

echo "7. A worker that crashes does not close the site"
build "gadia-worker:v$$" 'COPY migration.js /app/database/migrations/2999000000000_slow.js
USER root
RUN sed -i "s|exec node ace.js worker|exit 1|" /usr/local/bin/gadia-entrypoint
USER node'
if deploy "$ns" "${services[@]}" --set image.repository=gadia-worker --set image.tag=v$$ --timeout 25s; then fail "helm should tell that the update failed"; fi
kubectl -n "$ns" run visitor --image="$image" --image-pull-policy=IfNotPresent --restart=Never -l app.kubernetes.io/name=visitor \
  --overrides='{"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":1000,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"visitor","image":"'"$image"'","command":["sleep","600"],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}' >/dev/null
kubectl -n "$ns" wait --for=condition=Ready pod/visitor --timeout 30s >/dev/null
if deploy "$ns" "${services[@]}" --set image.repository=gadia-worker --set image.tag=v$$ --timeout 5s \
  --set 'networkPolicy.from[0].podSelector.matchLabels.app\.kubernetes\.io/name=visitor'; then fail "the worker should still fail"; fi
for _ in $(seq 1 10); do
  if [ "$(reach visitor gadia 80)" = open ]; then break; fi
  sleep 1
done
[ "$(reach visitor gadia 80)" = open ] || fail "the site should stay open"

echo "8. Uninstalling keeps the files"
helm -n "$ns" uninstall gadia --wait >"$work/out" 2>&1
[ "$(kubectl -n "$ns" get pvc -o name)" = persistentvolumeclaim/gadia-files ] || fail "the files should be kept"

echo "OK"
