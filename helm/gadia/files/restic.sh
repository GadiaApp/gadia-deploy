# shellcheck shell=sh disable=SC1010,SC1091,SC2034,SC2154
# Shared by send.sh and restore-files.sh, run with the image of restic
set -eu
die() {
  echo "Erreur : $*" >&2
  exit 1
}

# try <arguments of restic...>: leaves the cause of a failure in $reason
try() {
  code=0
  # In the background, so that this script receives the order to stop
  restic --retry-lock "${lock_wait:-5m}" "$@" >/dev/null 2>/tmp/errors &
  pid=$!
  trap 'kill "$pid" 2>/dev/null; wait "$pid" || true; exit 143' TERM INT
  wait "$pid" || code=$?
  trap - TERM INT
  reason=$(grep -E 'retrying|Permission|Fatal|rror' /tmp/errors | head -1 | cut -c1-300) || true
  # Some messages have none of these words
  [ -n "$reason" ] || reason=$(tail -1 /tmp/errors | cut -c1-300)
  return "$code"
}

# Leaves in $repository: ready or new. Another answer stops the script.
find_repository() {
  code=0
  # Without a limit, restic tries again for a very long time
  timeout 30 restic cat config --no-lock >/dev/null 2>/tmp/errors || code=$?
  case "$code" in
    0) repository=ready ;;
    10) repository=new ;;
    12) die "la clé de récupération n'est pas celle de ces sauvegardes." ;;
    *) die "la destination des sauvegardes est injoignable : $(grep -E 'retrying|Fatal|rror' /tmp/errors | head -1 | cut -c1-300)" ;;
  esac
}

# Leaves the backups in /tmp/snapshots. Never in a pipe: a failure of restic
# would be taken for an empty list.
list_snapshots() {
  restic snapshots --json --tag gadia --no-lock >/tmp/snapshots 2>/tmp/errors ||
    die "les sauvegardes n'ont pas pu être lues dans la destination : $(tail -1 /tmp/errors | cut -c1-300)"
}
