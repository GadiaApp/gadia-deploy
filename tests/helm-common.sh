# shellcheck shell=bash disable=SC2034,SC2154
# Shared by the tests of the chart. They need the cluster of helm-cluster.sh.
root=$(cd "$(dirname "$0")/.." && pwd)
export KUBECONFIG=${GADIA_KUBECONFIG:?start tests/helm-cluster.sh first}
chart=$root/helm/gadia
work=$(mktemp -d)
namespaces=() databases=()

finish() {
  local name
  for name in ${namespaces[@]+"${namespaces[@]}"}; do kubectl delete namespace "$name" --wait=false >/dev/null 2>&1 || true; done
  rm -rf "$work"
}
trap finish EXIT
trap 'exit 130' INT TERM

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
sql() { admin_sql "$2" "$1"; }
