# shellcheck shell=bash disable=SC2034
# Shared by the tests of the command: a temporary installation, removed at the
# end. The test sets "image" first.
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
domain=ecole.example.com
export GADIA_DIR=$work/gadia GADIA_PROJECT="gadia-install-$$"
# Each test has its own ports, below 32768: above, Linux may already have given
# them to an outgoing connection
export GADIA_HTTP_PORT=28080 GADIA_HTTPS_PORT=28443 GADIA_LOCAL_PORT=23333
env=$GADIA_DIR/gadia.env
restic=$(sed -n 's/^RESTIC_IMAGE=//p' "$root/cli/backup.sh")

on_finish=:
finish() {
  $on_finish >/dev/null 2>&1 || true
  docker ps -aq --filter "label=com.docker.compose.project=$GADIA_PROJECT" | xargs docker rm -fv >/dev/null 2>&1 || true
  docker ps -aq --filter "label=app.gadia.tool=$GADIA_PROJECT" | xargs docker rm -fv >/dev/null 2>&1 || true
  for name in busy s3 sftp smtp solver registry list; do docker rm -fv "$GADIA_PROJECT-$name" >/dev/null 2>&1 || true; done
  for kind in volume network; do
    docker $kind ls -q --filter "label=com.docker.compose.project=$GADIA_PROJECT" | xargs docker $kind rm >/dev/null 2>&1 || true
  done
  docker volume ls -q --filter "name=^${GADIA_PROJECT}_" | xargs docker volume rm >/dev/null 2>&1 || true
  # The backups in a folder belong to root
  docker run --rm -v "$work:/work" --entrypoint find "$restic" /work -mindepth 1 -delete >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap finish EXIT
trap 'exit 130' INT TERM

fail() {
  echo "FAILED: $1"
  [ ! -s "$work/out" ] || tail -30 "$work/out"
  exit 1
}

sql() { docker exec -i "$GADIA_PROJECT-db-1" psql -qU gadia -d gadia -v ON_ERROR_STOP=1 -Atc "$1"; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
# in_files <script>: runs it in the volume of the files, as the application
in_files() { docker run --rm -u 1000:1000 -v "${GADIA_PROJECT}_files:/data" -w /data --entrypoint sh "$restic" -ec "$1"; }

# refused <expected message> <arguments...>
refused() {
  local expected=$1 code=0
  shift
  gadia "$@" </dev/null || code=$?
  [ "$code" != 0 ] || fail "\"$*\" should be refused"
  grep -qi -- "$expected" "$work/out" || fail "the message should mention: $expected"
  cat "$work/out" >>"$work/all"
}

# restic_in <folder> <arguments...>: reads the backups without the command
restic_in() {
  local folder=$1
  shift
  docker run --rm --network none -e RESTIC_PASSWORD="$(sed -n 's/^RESTIC_PASSWORD=//p' "$GADIA_DIR/backup.env")" \
    -e RESTIC_REPOSITORY=/repo -v "$folder:/repo" "$restic" --no-cache "$@"
}

# What the browser of a person sends, through a proxy by default. A test that
# lets Caddy answer changes $entrance.
entrance=
request() {
  local path=$1
  shift
  curl -sS -H "Host: $domain" -H "Origin: https://$domain" -H 'X-Forwarded-Proto: https' \
    -H 'Content-Type: application/json' -k --resolve "$domain:$GADIA_HTTPS_PORT:127.0.0.1" \
    "$@" "${entrance:-http://127.0.0.1:$GADIA_LOCAL_PORT}/api/$path"
}

# open_session <login> <code>: chooses a password, and leaves the cookies in $cookies
open_session() {
  request auth/activation -f -D "$work/headers" -o "$work/session" \
    -d "{\"login\":\"$1\",\"code\":\"$2\",\"password\":\"une phrase assez courte\"}" || return 1
  cookies=$(tr -d '\r' <"$work/headers" | grep -i '^set-cookie:' | cut -d' ' -f2 | tr '\n' ' ')
}

session_status() { request auth/session -o /dev/null -w '%{http_code}' -H "Cookie: $cookies"; }

# shown <Identifiant|Code>: what the last command gave
shown() { sed -n "s/^  $1 *: //p" "$work/out"; }

# new_admin <first name> <last name>: leaves its login and its code
new_admin() {
  printf '%s\n' "$1" "$2" | gadia admin || return 1
  login=$(shown Identifiant) code=$(shown Code)
  [ -n "$login" ] && [ -n "$code" ]
}
