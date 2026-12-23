# shellcheck shell=sh disable=SC1010,SC1091,SC2034,SC2154
# Run with the image of PostgreSQL: everything in one transaction, with the
# comment that restore-check.sh reads
set -eu
if [ "$(cat /work/state)" = "done" ]; then exit 0; fi
fail() {
  echo "Erreur : $*" >&2
  exit 1
}
[ "$(cat /work/postgres)" -le "$(pg_restore --version | sed 's/[^0-9]*\([0-9]*\).*/\1/')" ] ||
  fail "cette sauvegarde vient d'un PostgreSQL plus récent."
echo "Chargement de la base…"
# First entirely written: a cut script would be taken for a complete one
pg_restore --no-owner --no-privileges --no-comments -f /work/database.sql /backup/database.dump || fail "la base de la sauvegarde est illisible."
cat >>/work/database.sql <<END
select format('comment on database %I is %L', current_database(), 'gadia-restore:$SNAPSHOT') \gexec
END
psql -Xq -1 -v ON_ERROR_STOP=1 -f /work/database.sql >/dev/null || fail "la base de la sauvegarde n'a pas pu être chargée. Rien n'a été enregistré."
rm -rf /data/.restoring /work/database.sql /backup/database.dump /backup/config
echo "Restauration terminée."
