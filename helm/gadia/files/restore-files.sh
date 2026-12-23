# shellcheck shell=sh disable=SC1010,SC1091,SC2034,SC2154
# Checks the backup, then puts its files in place. The database comes after:
# as long as it is empty, all of this can start again.
. /scripts/restic.sh
if [ "$(cat /work/state)" = "done" ]; then exit 0; fi

find_repository
[ "$repository" = ready ] || die "il n'y a pas de sauvegarde de Gadia dans cette destination."
if [ "$STORAGE" = local ] && [ ! -e /data/.restoring ] && [ -n "$(find /data/files -type f 2>/dev/null | head -1)" ]; then
  die "le volume a déjà des fichiers, rien n'a changé. Utilisez un volume vide."
fi

echo "Lecture de la sauvegarde…"
list_snapshots
id=$(jq -r --arg id "$SNAPSHOT" 'if $id == "latest" then last else (map(select(.id | startswith($id))) | if length == 1 then first else null end) end | .id // ""' /tmp/snapshots)
[ -n "$id" ] || die "la sauvegarde $SNAPSHOT est introuvable."
rm -rf /backup/config /backup/database.dump /backup/manifest.json
try restore "$id:/backup" --no-lock --target /backup --exclude /data || die "la sauvegarde est abîmée ou illisible : $reason"
manifest() { jq -r "$1" /backup/manifest.json; }
[ "$(manifest .format)" = 1 ] || die "cette sauvegarde vient d'une version plus récente de Gadia."
[ "$(sha256sum /backup/database.dump | cut -d' ' -f1)" = "$(manifest .database.sha256)" ] ||
  die "la sauvegarde est abîmée : la base ne correspond pas à son empreinte."
[ "$(manifest .storage)" = "$STORAGE" ] ||
  die "les fichiers de cette sauvegarde sont dans un autre stockage ($(manifest .storage)). Réglez storage.disk de la même façon."
for name in APP_KEY MFA_KEY_BASE64 JWT_PRIVATE_KEY_BASE64; do
  # Never given as an argument, which other processes could read
  value=$(printenv "$name") || value=
  grep -qxF -f - /backup/config/gadia.env <<END || die "les secrets de cette instance ne sont pas ceux de la sauvegarde ($name) : ses données seraient illisibles. Reprenez-les de config/gadia.env."
$name=$value
END
done
manifest .postgres >/work/postgres

if [ "$STORAGE" = local ]; then
  touch /data/.restoring
  rm -rf /data/files.restored
  mkdir /data/files.restored
  try restore "$id:/backup/data/files" --no-lock --target /data/files.restored || die "les fichiers de la sauvegarde n'ont pas pu être lus : $reason"
  rm -rf /data/files
  mv /data/files.restored /data/files
fi
