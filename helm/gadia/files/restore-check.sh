# shellcheck shell=sh disable=SC1010,SC1091,SC2034,SC2154
# Run with the image of PostgreSQL. Only an empty database receives a backup:
# its comment then tells which one, so that a new start does not load it again.
set -eu
tables=$(psql -XAtc "select count(*) from pg_tables where schemaname not in ('pg_catalog', 'information_schema')") || {
  echo "Erreur : la base de données ne répond pas." >&2
  exit 1
}
if [ "$tables" = 0 ]; then
  echo new >/work/state
  exit 0
fi
loaded=$(psql -XAtc "select shobj_description(oid, 'pg_database') from pg_database where datname = current_database()")
if [ "$loaded" != "gadia-restore:$SNAPSHOT" ]; then
  echo "Erreur : la base a déjà des données, rien n'a changé. Utilisez une base vide, ou retirez restore.snapshot." >&2
  exit 1
fi
rm -f /data/.restoring
echo done >/work/state
