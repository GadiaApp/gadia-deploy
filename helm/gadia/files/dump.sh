# shellcheck shell=sh disable=SC1010,SC1091,SC2034,SC2154
# Run with the image of PostgreSQL. Not compressed: restic does it, and can then
# send the changes only.
set -eu
echo "Copie de la base…"
pg_dump -Fc -Z0 -f /backup/database.dump || {
  echo "Erreur : la base de données n'a pas pu être copiée." >&2
  exit 1
}
pg_dump --version | sed 's/[^0-9]*\([0-9]*\).*/\1/' >/work/postgres
