# shellcheck shell=sh disable=SC1010,SC1091,SC2034,SC2154
# The same content, names, tags and retention as cli/backup.sh
. /scripts/restic.sh
incomplete=incomplete-$SERVER

find_repository
if [ "$repository" = new ]; then
  # "gadia restore" writes the key it is given in this form
  if ! printf '%s' "$RESTIC_PASSWORD" | grep -qxE '([A-Z0-9]{4}-){7}[A-Z0-9]{4}'; then
    die "la clé de récupération n'a pas la bonne forme : huit groupes de quatre lettres majuscules ou chiffres, séparés par des tirets."
  fi
  try init || die "la destination ne peut pas être préparée : $reason"
fi
list_snapshots
last=$(jq -r 'last | .tags // [] | map(select(startswith("server="))) | first // "" | ltrimstr("server=")' /tmp/snapshots)
former=$(jq -r 'last | .time // "" | .[0:10]' /tmp/snapshots)
case "$last" in
  '' | "$SERVER" | "${REPLACES:-$SERVER}") ;;
  *) die "un autre serveur sauvegarde dans cette destination : $last. Si cette instance prend sa place, réglez backup.replaces=$last" ;;
esac

version=$(cat /work/version)
printf '{"format":1,"version":"%s","image":"%s","postgres":%s,"createdAt":"%s","storage":"%s","database":{"sha256":"%s","bytes":%s}}\n' \
  "$version" "$IMAGE" "$(cat /work/postgres)" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$STORAGE" \
  "$(sha256sum /backup/database.dump | cut -d' ' -f1)" "$(stat -c %s /backup/database.dump)" >/backup/manifest.json
set -- /backup/database.dump /backup/config /backup/manifest.json
if [ "$STORAGE" = local ]; then
  set -- "$@" /backup/data/files
else
  echo "Attention : les fichiers de l'établissement sont dans S3, ils ne font pas partie de cette sauvegarde." >&2
fi

echo "Envoi de la sauvegarde…"
# What a job that was cut short left behind
try unlock || true
lock_wait=10s
try forget --tag "$incomplete" --unsafe-allow-remove-all || true
lock_wait=5m
# The snapshot is only named "gadia" once it is complete
try backup --host gadia --tag "$incomplete" "$@" || {
  cause=$reason
  try forget --tag "$incomplete" --unsafe-allow-remove-all || true
  die "la sauvegarde a échoué : ${cause:-cause inconnue}"
}
try tag --tag "$incomplete" --set "gadia,server=$SERVER,version=$version" || die "la sauvegarde n'a pas pu être terminée : $reason"
echo "Sauvegarde terminée."

try forget --group-by '' --tag gadia --keep-within 1d --keep-daily 7 --keep-weekly 4 --keep-monthly 12 --prune ||
  echo "Attention : les anciennes sauvegardes n'ont pas pu être supprimées : $reason" >&2
if [ "$(date -u +%u)" = 7 ] && [ "$former" != "$(date -u +%F)" ]; then
  echo "Contrôle de la semaine…"
  try check --read-data-subset=5% || die "le contrôle des sauvegardes a échoué : $reason"
fi
