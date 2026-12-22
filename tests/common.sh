# shellcheck shell=bash disable=SC2034
# Shared by the tests of the command: a temporary installation, removed at the
# end. The test sets "image" first.
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
domain=ecole.example.com
export GADIA_DIR=$work/gadia GADIA_PROJECT="gadia-install-$$"
export GADIA_HTTP_PORT=28080 GADIA_HTTPS_PORT=28443 GADIA_LOCAL_PORT=23333
env=$GADIA_DIR/gadia.env

finish() {
  docker ps -aq --filter "label=com.docker.compose.project=$GADIA_PROJECT" | xargs docker rm -fv >/dev/null 2>&1 || true
  docker rm -f "$GADIA_PROJECT-busy" >/dev/null 2>&1 || true
  for kind in volume network; do
    docker $kind ls -q --filter "label=com.docker.compose.project=$GADIA_PROJECT" | xargs docker $kind rm >/dev/null 2>&1 || true
  done
  rm -rf "$work"
}
trap finish EXIT
trap 'exit 130' INT TERM

fail() {
  echo "FAILED: $1"
  [ ! -s "$work/out" ] || tail -30 "$work/out"
  exit 1
}
