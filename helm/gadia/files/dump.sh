# shellcheck shell=sh disable=SC1010,SC1091,SC2034,SC2154
# Run with the image of PostgreSQL. Not compressed: restic does it, and can then
# send the changes only.
set -eu
query() {
  psql -XAtc "$1" || {
    echo "Erreur : la base de données ne répond pas." >&2
    exit 1
  }
}
# Loaded in one transaction, so that it is either absent or complete. An empty
# backup would otherwise become the latest one. The table alone proves nothing:
# /api/health/ready creates it.
migrations=0
exists=$(query "select to_regclass('adonis_schema') is not null")
if [ "$exists" = t ]; then migrations=$(query "select count(*) from adonis_schema"); fi
if [ "$migrations" = 0 ]; then
  echo "Erreur : la base est vide, une restauration n'est sans doute pas terminée. Rien n'a été sauvegardé." >&2
  exit 1
fi
echo "Copie de la base…"
# The rights given to other roles mean nothing on another server
pg_dump --no-privileges -Fc -Z0 -f /backup/database.dump || {
  echo "Erreur : la base de données n'a pas pu être copiée." >&2
  exit 1
}
pg_dump --version | sed 's/[^0-9]*\([0-9]*\).*/\1/' >/work/postgres
