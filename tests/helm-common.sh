# shellcheck shell=bash disable=SC2034,SC2154
# Shared by the tests of the chart. They need the cluster of helm-cluster.sh.
root=$(cd "$(dirname "$0")/.." && pwd)
export KUBECONFIG=${GADIA_KUBECONFIG:?start tests/helm-cluster.sh first}
chart=$root/helm/gadia
# Also used after common.sh, which has its own folder and its own end
: "${work:=$(mktemp -d)}"
namespaces=()
recovery_key=ABCD-EFGH-JKLM-NPQR-STUV-WXYZ-2345-6789

finish_cluster() {
  local name
  for name in ${namespaces[@]+"${namespaces[@]}"}; do kubectl delete namespace "$name" --wait=false >/dev/null 2>&1 || true; done
}
if declare -F finish >/dev/null; then
  on_finish=finish_cluster
else
  trap 'finish_cluster; rm -rf "$work"' EXIT
  trap 'exit 130' INT TERM
fi

fail() {
  local name
  echo "FAILED: $1"
  [ ! -s "$work/out" ] || tail -30 "$work/out"
  for name in ${namespaces[@]+"${namespaces[@]}"}; do
    echo "-- $name"
    kubectl -n "$name" get pods 2>&1 || true
    kubectl -n "$name" get events --sort-by=.lastTimestamp 2>/dev/null | tail -12 || true
    kubectl -n "$name" logs -l app.kubernetes.io/name=gadia --all-containers --prefix --tail 8 2>/dev/null | cut -c1-300 || true
  done
  exit 1
}

# Commands of the administrator of the database
admin_sql() { kubectl -n services exec -i deploy/database -- psql -qAtU postgres -v ON_ERROR_STOP=1 -d "${2:-postgres}" -c "$1"; }

# new_instance <namespace>: with its database, whose user has no special right,
# and the secret of the application
new_instance() {
  local name=$1 password
  password=$(openssl rand -hex 16)
  namespaces+=("$name")
  kubectl create namespace "$name" >/dev/null
  kubectl label namespace "$name" pod-security.kubernetes.io/enforce=restricted >/dev/null
  admin_sql "create role \"$name\" login password '$password'"
  admin_sql "create database \"$name\" owner \"$name\""
  docker run --rm --network none "$image" keys | grep -v '^DB_PASSWORD=' >"$work/$name.env"
  if [ -n "${2:-}" ]; then grep -E '^(APP_KEY|MFA_KEY|JWT_)' "$2" >"$work/$name.env"; fi
  cat >>"$work/$name.env" <<END
DB_HOST=database.services.svc.cluster.local
DB_USER=$name
DB_PASSWORD=$password
DB_DATABASE=$name
DB_SSL_CA_BASE64=$(kubectl -n services get secret database -o jsonpath='{.data.ca\.pem}')
END
  kubectl -n "$name" create secret generic gadia --from-env-file="$work/$name.env" >/dev/null
}

# deploy <namespace> <arguments of helm...>
deploy() {
  local name=$1
  shift
  helm upgrade --install gadia "$chart" -n "$name" --set domain=ecole.example.com --set secretName=gadia \
    --set image.repository="${image%:*}" --set image.tag="${image##*:}" --wait --timeout 100s "$@" >"$work/out" 2>&1
}
web() { kubectl -n "$1" exec deploy/gadia -c web -- node -e "fetch('http://127.0.0.1:3333$2').then(async (r) => console.log(r.status, await r.text()))"; }
db() { admin_sql "$2" "$1"; }

# backup_secret <namespace> <repository> [key]
backup_secret() {
  kubectl -n "$1" delete secret backup --ignore-not-found >/dev/null
  kubectl -n "$1" create secret generic backup --from-literal=RESTIC_REPOSITORY="$2" --from-literal=RESTIC_PASSWORD="${3:-$recovery_key}" \
    --from-literal=AWS_ACCESS_KEY_ID=access-key-id --from-literal=AWS_SECRET_ACCESS_KEY=s3-very-secret >/dev/null
}

# back_up <namespace>: now, and leaves the messages in $work/out
back_up() {
  local job=now-$RANDOM result container
  kubectl -n "$1" create job "$job" --from=cronjob/gadia-backup >/dev/null
  for _ in $(seq 1 180); do
    result=$(kubectl -n "$1" get job "$job" -o jsonpath='{.status.succeeded}/{.status.failed}')
    case "$result" in /) sleep 0.5 ;; *) break ;; esac
  done
  # One by one: a container that never started hides the messages of the others
  for container in prepare dump send; do
    kubectl -n "$1" logs "job/$job" -c "$container" 2>&1 || true
  done >"$work/out"
  cat "$work/out" >>"$work/all"
  [ "$result" = 1/ ]
}

# restic_reader <namespace> <arguments...>: what is really in the backups
restic_reader() {
  local ns=$1
  shift
  if ! kubectl -n "$ns" get pod reader >/dev/null 2>&1; then
    kubectl -n "$ns" run reader --image="$(sed -n 's/^  restic: //p' "$chart/values.yaml")" --restart=Never --overrides='{"spec":{"enableServiceLinks":false,"securityContext":{"runAsNonRoot":true,"runAsUser":1000,"seccompProfile":{"type":"RuntimeDefault"}},"containers":[{"name":"reader","image":"'"$(sed -n 's/^  restic: //p' "$chart/values.yaml")"'","command":["sleep","900"],"envFrom":[{"secretRef":{"name":"backup"}}],"securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}' >/dev/null
    kubectl -n "$ns" wait --for=condition=Ready pod/reader --timeout 60s >/dev/null
  fi
  kubectl -n "$ns" exec reader -- restic --no-cache --no-lock "$@"
}
