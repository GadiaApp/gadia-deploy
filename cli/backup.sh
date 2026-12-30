# shellcheck shell=bash disable=SC2016,SC2034
# Backups, used by the "gadia" command. Everything goes into one encrypted
# snapshot: /backup/{database.dump,config,manifest.json,data/files}.
RESTIC_IMAGE=restic/restic:0.20.0@sha256:93999df80d4ac6cb148e82d2ef1fe6a81996f17ff535e772723538211b31555a
TOOL_LABEL=app.gadia.tool=$PROJECT
BACKUP_FILE=$GADIA_DIR/backup.env
STATE_FILE=$GADIA_DIR/backup.state
# Replaced while a new destination is tried
backup_env=$BACKUP_FILE

backup_setting() {
  [ -f "$backup_env" ] || return 0
  sed -n "s/^$1=//p" "$backup_env" | tail -1
}

state_get() {
  [ -f "$STATE_FILE" ] || return 0
  sed -n "s/^$1=//p" "$STATE_FILE" | tail -1
}

# state_set <name> <value>, an empty value removes it
state_set() {
  {
    if [ -f "$STATE_FILE" ]; then grep -v "^$1=" "$STATE_FILE" || true; fi
    [ -z "$2" ] || printf '%s=%s\n' "$1" "$2"
  } >"$STATE_FILE.new"
  mv "$STATE_FILE.new" "$STATE_FILE"
}

is_destination() {
  case "$1" in
    / | *[[:space:]]*) return 1 ;;
    /*) case "$1" in *[:,]*) return 1 ;; esac ;;
    s3:http://?*/?* | s3:https://?*/?* | sftp:?*@?*:/?*) ;;
    *) return 1 ;;
  esac
}

check_destination() {
  is_destination "$1" ||
    die "la destination n'est pas valide : $1. Exemples : /mnt/sauvegardes, s3:https://s3.exemple.fr/seau, sftp:gadia@serveur:/sauvegardes"
  case "$1/" in "$GADIA_DIR"/*) die "les sauvegardes ne peuvent pas être dans $GADIA_DIR : elles disparaîtraient avec Gadia." ;; esac
}

# helper <docker options...> <script>: a small Linux container with the volume
# that holds a backup being prepared
helper() {
  docker run --rm --label "$TOOL_LABEL" --network none --log-driver none --read-only --tmpfs /tmp \
    --cap-drop ALL --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER --security-opt no-new-privileges \
    -v "${PROJECT}_backup:/backup" "${@:1:$#-1}" --entrypoint sh "$RESTIC_IMAGE" -euc "${!#}"
}

# restic_run <arguments...>, with more options for Docker in $restic_options
restic_options=()
restic_limit=86400
# Only labelled with the lock held, to be found again after an interruption.
# A name would not do: Docker frees it a little after the container ends.
restic_label=()
restic_run() {
  local destination repository options=() arguments=(--retry-lock 5m)
  destination=$(backup_setting GADIA_BACKUP)
  repository=$destination
  case "$destination" in
    /*)
      # Unlike -v, --mount refuses a folder that does not exist
      options=(--mount "type=bind,source=$destination,target=/repo")
      repository=/repo
      ;;
    sftp:*)
      options=(-v "$GADIA_DIR/ssh:/ssh")
      arguments+=(-o "sftp.args=-i /ssh/id_ed25519 -o UserKnownHostsFile=/ssh/known_hosts -o StrictHostKeyChecking=accept-new -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=30")
      ;;
  esac
  docker run --rm ${restic_label[@]+"${restic_label[@]}"} --hostname "$(backup_setting GADIA_SERVER)" --log-driver none \
    --read-only --tmpfs /tmp --cap-drop ALL --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER \
    --security-opt no-new-privileges --env-file "$backup_env" -e "RESTIC_REPOSITORY=$repository" \
    -e RESTIC_CACHE_DIR=/cache -v "${PROJECT}_backup:/backup" -v "${PROJECT}_backup-cache:/cache" \
    ${options[@]+"${options[@]}"} ${restic_options[@]+"${restic_options[@]}"} \
    --entrypoint timeout "$RESTIC_IMAGE" "$restic_limit" restic "${arguments[@]}" "$@"
}

# The same without output. The cause of a failure is left in $reason.
restic_try() {
  local code=0
  reason=$(restic_run "$@" 2>&1 >/dev/null) || code=$?
  reason=$(printf '%s\n' "$reason" | grep -E 'retrying|ssh:|Permission|Fatal|rror' | head -1 | cut -c1-300) || true
  return $code
}

# Leaves in $repository: ready, new, locked (another key), missing or unreachable
find_repository() {
  local code=0 destination
  destination=$(backup_setting GADIA_BACKUP)
  repository=missing
  case "$destination" in /*) [ -d "$destination" ] || return 0 ;; esac
  # Without a limit, restic tries again for a very long time
  restic_limit=30
  restic_try cat config --no-lock || code=$?
  restic_limit=86400
  case $code in
    0) repository=ready ;;
    10) repository=new ;;
    12) repository=locked ;;
    *) repository=unreachable ;;
  esac
}

unreachable() {
  local destination
  destination=$(backup_setting GADIA_BACKUP)
  case "$destination" in
    sftp:*)
      die "la destination est injoignable : ${reason:-aucune réponse}. Vérifiez que la ligne de $GADIA_DIR/ssh/id_ed25519.pub est dans ~/.ssh/authorized_keys, sur le serveur de sauvegarde."
      ;;
    *) die "la destination $destination est injoignable : ${reason:-aucune réponse}" ;;
  esac
}

# Stops what an interrupted command left behind
clean_tools() {
  local containers
  containers=$(docker ps -aq --filter "label=$TOOL_LABEL") || return 0
  # shellcheck disable=SC2086 # one word for each container
  [ -z "$containers" ] || docker rm -fv $containers >/dev/null 2>&1 || true
}
clean_staging() {
  clean_tools
  helper 'cd /backup && rm -rf config database.dump manifest.json' >/dev/null 2>&1 || true
}

# With our own lock held, a lock of this server is always an abandoned one.
# Those of other servers are only removed by restic, once they are old.
unlock_repository() {
  local locks lock mine=1
  locks=$(restic_run list locks --no-lock 2>/dev/null) || return 0
  [ -n "$locks" ] || return 0
  for lock in $locks; do
    grep -q "\"hostname\": *\"$(backup_setting GADIA_SERVER)\"" < <(restic_run cat lock "$lock" --no-lock 2>/dev/null) || mine=''
  done
  if [ -n "$mine" ]; then restic_try unlock --remove-all || true; else restic_try unlock || true; fi
}

random() { LC_ALL=C tr -dc "$1" </dev/urandom 2>/dev/null | head -c "$2" || true; }

# The key as it is written: groups of 4, whatever the way it was typed
format_key() {
  printf '%s' "$1" | tr -d '[:space:]-' | tr '[:lower:]' '[:upper:]' | sed 's/..../&-/g; s/-$//'
}

ask_secret() {
  printf '%s : ' "$1"
  IFS= read -rs answer || die "aucune réponse reçue."
  say
}

# write_access <file> <destination> <key>: S3 access comes from the
# environment, the current settings or a question
write_access() {
  local file=$1 destination=$2 key=$3 server id='' secret='' region
  server=$(backup_setting GADIA_SERVER)
  region=${AWS_DEFAULT_REGION:-$(backup_setting AWS_DEFAULT_REGION)}
  case "$destination" in
    s3:*)
      id=${AWS_ACCESS_KEY_ID:-} secret=${AWS_SECRET_ACCESS_KEY:-}
      if [ -z "$id$secret" ] && [ "$destination" = "$(backup_setting GADIA_BACKUP)" ]; then
        id=$(backup_setting AWS_ACCESS_KEY_ID) secret=$(backup_setting AWS_SECRET_ACCESS_KEY)
      fi
      if [ -z "$id" ] || [ -z "$secret" ]; then
        [ -z "$yes" ] || die "donnez l'accès S3 dans les variables AWS_ACCESS_KEY_ID et AWS_SECRET_ACCESS_KEY."
        ask "Identifiant de la clé d'accès S3" "$id"
        id=$answer
        ask_secret "Secret de la clé d'accès S3 (il ne s'affiche pas)"
        secret=$answer
      fi
      ;;
  esac
  (
    umask 077
    {
      say "# Accès aux sauvegardes de Gadia. Ce fichier doit rester privé."
      say "GADIA_BACKUP=$destination"
      say "GADIA_SERVER=${server:-gadia-$(random a-f0-9 12)}"
      say "RESTIC_PASSWORD=$key"
      if [ -n "$id" ]; then printf 'AWS_ACCESS_KEY_ID=%s\nAWS_SECRET_ACCESS_KEY=%s\n' "$id" "$secret"; fi
      if [ -n "${claim:-}" ]; then say "GADIA_CLAIM=1"; fi
      if [ -n "$region" ]; then say "AWS_DEFAULT_REGION=$region"; fi
    } >"$file"
  )
}

# The key of this server for SFTP
prepare_ssh() {
  case "$1" in sftp:*) ;; *) return 0 ;; esac
  if [ ! -f "$GADIA_DIR/ssh/id_ed25519" ]; then
    mkdir -p "$GADIA_DIR/ssh"
    chmod 700 "$GADIA_DIR/ssh"
    docker run --rm --network none --log-driver none -v "$GADIA_DIR/ssh:/ssh" --entrypoint ssh-keygen "$RESTIC_IMAGE" \
      -q -t ed25519 -N '' -C gadia -f /ssh/id_ed25519 || die "la clé SSH n'a pas pu être créée."
  fi
  [ -z "$yes" ] || return 0
  say "Sur le serveur de sauvegarde, ajoutez cette ligne dans le fichier ~/.ssh/authorized_keys :"
  say
  cat "$GADIA_DIR/ssh/id_ed25519.pub"
  say
  ask "Appuyez sur Entrée quand c'est fait" ""
}

confirm_key() {
  say
  say "Clé de récupération : $1"
  say
  say "Notez-la hors de ce serveur. Sans elle, personne ne pourra lire vos sauvegardes si ce serveur est perdu."
  while :; do
    ask "Pour confirmer, tapez ses 4 derniers caractères" ""
    [ "$(printf '%s' "$answer" | tr '[:lower:]' '[:upper:]')" != "${1##*-}" ] || return 0
    say "Ce ne sont pas les bons caractères."
  done
}

# set_destination <destination>
set_destination() {
  local destination=$1 key created='' claim=1 changed=1
  check_destination "$destination"
  [ "$destination" != "$(backup_setting GADIA_BACKUP)" ] || changed=''
  key=$(backup_setting RESTIC_PASSWORD)
  if [ -z "$key" ]; then
    created=1
    key=$(format_key "$(random A-HJ-NP-Z2-9 32)")
    [ ${#key} -eq 39 ] || die "la clé de récupération n'a pas pu être créée."
  fi
  on_exit "rm -f '$BACKUP_FILE.new'"
  write_access "$BACKUP_FILE.new" "$destination" "$key"
  backup_env=$BACKUP_FILE.new
  prepare_ssh "$destination"
  case "$destination" in
    /*) mkdir -p "$destination" 2>/dev/null || die "le dossier $destination ne peut pas être créé." ;;
  esac
  find_repository
  case $repository in
    ready) ;;
    new)
      if [ -n "$created" ] && [ -z "$yes" ]; then confirm_key "$key"; fi
      # In place first: a repository must never exist without its key
      if [ -f "$BACKUP_FILE" ]; then cp -p "$BACKUP_FILE" "$BACKUP_FILE.previous"; fi
      mv "$BACKUP_FILE.new" "$BACKUP_FILE"
      backup_env=$BACKUP_FILE
      restic_try init || {
        if [ -f "$BACKUP_FILE.previous" ]; then mv "$BACKUP_FILE.previous" "$BACKUP_FILE"; fi
        die "la destination ne peut pas être préparée : $reason"
      }
      rm -f "$BACKUP_FILE.previous"
      ;;
    locked) die "$destination contient déjà les sauvegardes d'une autre installation. Choisissez un autre dossier, ou utilisez gadia restore pour les retrouver." ;;
    *) unreachable ;;
  esac
  if [ -f "$BACKUP_FILE.new" ]; then mv "$BACKUP_FILE.new" "$BACKUP_FILE"; fi
  backup_env=$BACKUP_FILE
  if [ -n "$changed" ]; then
    state_set damaged ''
    state_set check ''
  fi
  if same_disk "$destination"; then
    warn "$destination est sur le disque de ce serveur : si ce disque tombe en panne, les sauvegardes sont perdues aussi."
  fi
  if [ -n "$created" ] && [ -n "$yes" ]; then
    say "La clé de récupération est dans $BACKUP_FILE. Copiez-la hors de ce serveur : sans elle, les sauvegardes sont illisibles."
  fi
}

# same_disk <destination>: whether it would be lost with this server
same_disk() {
  case "$1" in /*) ;; *) return 1 ;; esac
  local disk
  disk=$(df -P "$1" 2>/dev/null | awk 'NR == 2 { print $1 }')
  [ "$disk" = "$(df -P "$GADIA_DIR" | awk 'NR == 2 { print $1 }')" ]
}

database() { compose exec -T db "$@"; }

prepare_backup() {
  local bytes free storage
  bytes=$(database psql -U gadia -d gadia -Atc "select pg_database_size('gadia')" 2>/dev/null) ||
    die "la base de données ne répond pas. Lancez : gadia start"
  free=$(free_kb "$GADIA_DIR")
  [ "$free" -ge $((bytes / 1024 + 1024 * 1024)) ] ||
    die "il n'y a pas assez de place sur le disque pour préparer la sauvegarde. Il faut $((bytes / 1024 / 1024 / 1024 + 1)) Go libres."
  storage=$(setting STORAGE_DISK)
  if [ "$storage" = s3 ]; then
    warn "les fichiers de l'établissement sont dans S3 : ils ne font pas partie de cette sauvegarde."
  fi

  docker volume create "${PROJECT}_backup" >/dev/null
  # Not compressed: restic does it, and can then send the changes only
  database pg_dump -U gadia -Fc -Z0 gadia |
    helper -i 'cd /backup && rm -rf config database.dump manifest.json && cat >database.dump' ||
    die "la base de données n'a pas pu être copiée."
  local names=(gadia.env certs)
  if [ -f "$GADIA_DIR/compose.override.yml" ]; then names+=(compose.override.yml); fi
  COPYFILE_DISABLE=1 tar -C "$GADIA_DIR" -cf - "${names[@]}" |
    helper -i 'mkdir /backup/config && tar -xf - -C /backup/config' ||
    die "les réglages n'ont pas pu être copiés."
  helper -e "image=$(setting GADIA_IMAGE)" -e "version=$version" -e "storage=${storage:-local}" -e "postgres=$(postgres_version)" '
    cd /backup
    sha256=$(sha256sum database.dump | cut -d" " -f1)
    printf "{\"format\":1,\"version\":\"%s\",\"image\":\"%s\",\"postgres\":%s,\"createdAt\":\"%s\",\"storage\":\"%s\",\"database\":{\"sha256\":\"%s\",\"bytes\":%s}}\n" \
      "$version" "$image" "$postgres" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$storage" "$sha256" "$(stat -c %s database.dump)" >manifest.json
  ' || die "la sauvegarde n'a pas pu être préparée."
}

postgres_version() { sed -n 's/^ *image: postgres:\([0-9]*\).*/\1/p' "$GADIA_DIR/compose.yml"; }

check_repository() {
  find_repository
  case $repository in
    ready) ;;
    new) die "la destination $(backup_setting GADIA_BACKUP) est vide. Vérifiez que le bon disque est branché." ;;
    missing) die "le dossier $(backup_setting GADIA_BACKUP) est introuvable. Vérifiez que le disque est branché." ;;
    locked) die "la clé de $BACKUP_FILE n'est pas celle de la destination." ;;
    *) unreachable ;;
  esac
}

# The server that made the latest backup
last_server() {
  restic_run snapshots --json --tag gadia --no-lock 2>/dev/null | read_json '
    const last = JSON.parse(require("node:fs").readFileSync(0, "utf8")).at(-1)
    console.log(last?.tags.find((tag) => tag.startsWith("server="))?.slice(7) ?? "")'
}

# Two servers would remove the backups of each other
check_owner() {
  local last
  last=$(last_server) || die "les sauvegardes n'ont pas pu être lues dans la destination."
  if [ -z "$last" ] || [ "$last" = "$server" ] || [ -n "$(backup_setting GADIA_CLAIM)" ]; then return 0; fi
  die "un autre serveur sauvegarde maintenant dans $(backup_setting GADIA_BACKUP). Si celui-ci doit prendre sa place, lancez : gadia backup --to $(backup_setting GADIA_BACKUP)"
}

# verify <check options...>: damage stays known until everything is read again.
# Returns 1 when the destination could not be read.
verify() {
  local cause
  if restic_try check "$@"; then
    state_set check "$(date +%s)"
    state_set damaged ''
    return 0
  fi
  cause=$reason
  find_repository
  if [ $repository != ready ]; then
    warn "la destination n'a pas pu être contrôlée : $cause"
    return 1
  fi
  state_set damaged "$(date +%s)"
  die_damaged
}
die_damaged() {
  die "le contenu de la destination est abîmé. Choisissez une nouvelle destination avec gadia backup --to, ou contrôlez-la de nouveau avec gadia backup --check."
}

# The snapshot is only named "gadia" once it is complete
run_backup() {
  local code=0 now paths=(/backup/database.dump /backup/config /backup/manifest.json) version server incomplete
  # Also on an interruption
  LAST_ERROR="la sauvegarde a été interrompue"
  on_exit 'finish_backup'
  clean_tools
  check_repository
  server=$(backup_setting GADIA_SERVER) incomplete=incomplete-$server
  check_owner
  version=$(docker image inspect "$(setting GADIA_IMAGE)" --format '{{index .Config.Labels "org.opencontainers.image.version"}}' 2>/dev/null) || version=inconnue
  say "Sauvegarde de Gadia…"
  prepare_backup
  unlock_repository
  restic_try forget --tag "$incomplete" --unsafe-allow-remove-all || true
  if [ "$(setting STORAGE_DISK)" != s3 ]; then
    paths+=(/backup/data/files)
    restic_options=(-v "${PROJECT}_files:/backup/data:ro")
  fi
  restic_try backup --host gadia --tag "$incomplete" "${paths[@]}" || code=$?
  restic_options=()
  if [ $code != 0 ]; then
    local cause=$reason
    restic_try forget --tag "$incomplete" --unsafe-allow-remove-all || true
    die "la sauvegarde a échoué : ${cause:-cause inconnue}"
  fi
  restic_try tag --tag "$incomplete" --set "gadia,server=$server,version=$version" || die "la sauvegarde n'a pas pu être terminée : $reason"
  now=$(date +%s)
  state_set success "$now"
  if [ -n "$(backup_setting GADIA_CLAIM)" ]; then
    (umask 077 && grep -v '^GADIA_CLAIM=' "$BACKUP_FILE" >"$BACKUP_FILE.new") && mv "$BACKUP_FILE.new" "$BACKUP_FILE"
  fi
  say "Sauvegarde terminée."

  restic_try forget --group-by '' --tag gadia --keep-within 1d --keep-daily 7 --keep-weekly 4 --keep-monthly 12 --prune && reason='' ||
    warn "les anciennes sauvegardes n'ont pas pu être supprimées : $reason"
  state_set cleanup "$reason"
  local checked
  checked=$(state_get check)
  if [ $((now - ${checked:-0})) -ge $((7 * 86400)) ]; then
    if [ -n "$(state_get damaged)" ]; then verify --read-data || true; else verify --read-data-subset=5% || true; fi
  fi
  [ -z "$(state_get damaged)" ] || die_damaged
  LAST_ERROR=
}

finish_backup() {
  clean_staging
  if [ -n "$LAST_ERROR" ]; then state_set failure "$(date +%s)"; fi
  state_set error "$LAST_ERROR"
}

# With docker, since the server may have no tool to read JSON
read_json() { docker run --rm -i --network none --log-driver none --entrypoint node "$image" -e "$1" "${@:2}"; }

# Oldest first: identifier, date, version, size
list_backups() {
  restic_run snapshots --json --tag gadia --no-lock 2>/dev/null | read_json '
    const { TZ = "Europe/Paris" } = process.env
    for (const s of JSON.parse(require("node:fs").readFileSync(0, "utf8"))) {
      const date = new Date(s.time).toLocaleString("fr-FR", { timeZone: TZ, dateStyle: "short", timeStyle: "short" })
        .replace(" ", " à ")
      const version = s.tags.find((tag) => tag.startsWith("version="))?.slice(8) ?? "inconnue"
      const size = Math.max(1, Math.round((s.summary?.total_bytes_processed ?? 0) / 1e6))
      console.log(`${s.short_id}  ${date}  version ${version}  ${size} Mo`)
    }'
}

backup() {
  local destination='' list='' check='' yes='' image given=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --to)
        [ $# -ge 2 ] || misuse "il manque une valeur après --to"
        destination=$2 given=1
        shift
        ;;
      --list) list=1 ;;
      --check) check=1 ;;
      --yes) yes=1 ;;
      *) misuse "option inconnue : $1" ;;
    esac
    shift
  done
  image=$(setting GADIA_IMAGE)
  if [ -z "$given" ] && [ ! -f "$BACKUP_FILE" ]; then
    die "aucune destination n'est réglée. Lancez : gadia backup --to <destination>"
  fi
  if [ -n "$list" ]; then
    check_repository
    list_backups || die "les sauvegardes n'ont pas pu être lues."
    return 0
  fi
  lock
  if [ -n "$(restore_step)" ]; then
    state_set error "une restauration ou une mise à jour n'est pas terminée"
    check_restored
  fi
  if [ -n "$check" ]; then
    clean_tools
    check_repository
    say "Lecture de toutes les sauvegardes…"
    unlock_repository
    if [ -n "$(state_get damaged)" ]; then check=damaged; fi
    verify --read-data || die "le contrôle n'est pas terminé. Relancez : gadia backup --check"
    say "Les sauvegardes sont en bon état."
    if [ "$check" = damaged ]; then state_set error ''; fi
    return 0
  fi
  if [ -n "$given" ]; then
    set_destination "$destination"
    schedule_backups
  fi
  run_backup
}

has_systemd() { [ "$GADIA_DIR" = /opt/gadia ] && [ -d /run/systemd/system ]; }

# Every night and every two hours of the day, once a destination is set
schedule_backups() {
  if has_systemd; then
    cp "$GADIA_DIR"/systemd/gadia-backup.* /etc/systemd/system/ && systemctl daemon-reload &&
      systemctl enable --now --quiet gadia-backup.timer ||
      warn "la sauvegarde automatique n'a pas pu être activée. Relancez la commande avec sudo."
  else
    warn "ce serveur n'a pas systemd. Pour sauvegarder chaque nuit et toutes les deux heures en journée, ajoutez cette ligne avec crontab -e : 30 2,7,9,11,13,15,17,19 * * * $GADIA_DIR/bin/gadia backup"
  fi
}

show_date() { date -d "@$1" '+%d/%m/%Y à %H:%M' 2>/dev/null || date -r "$1" '+%d/%m/%Y à %H:%M'; }

backup_summary() {
  local success
  success=$(state_get success)
  if [ -n "$success" ]; then show_date "$success"; else say aucune; fi
}

# Leaves in $alert what is wrong with the backups, and in $advice what to do
find_alert() {
  local success error
  success=$(state_get success) error=$(state_get error) alert='' advice=''
  if [ ! -f "$BACKUP_FILE" ]; then
    alert="aucune destination n'est réglée"
    advice="Lancez : gadia backup --to <destination>"
  elif [ -n "$(state_get damaged)" ]; then
    alert="la destination est abîmée"
    advice="Choisissez une nouvelle destination avec gadia backup --to, ou contrôlez-la de nouveau avec gadia backup --check"
  elif [ -n "$error" ]; then
    alert="le dernier essai a échoué : $error"
    advice="Une fois la cause réglée, lancez : gadia backup"
  elif [ $(($(date +%s) - ${success:-0})) -gt $((48 * 3600)) ]; then
    alert="la dernière a plus de 48 heures ($(backup_summary))"
    advice="Lancez : gadia backup. Si cela se reproduit : journalctl -u gadia-backup"
  fi
}

report_backups() {
  local alert advice cleanup
  find_alert
  cleanup=$(state_get cleanup)
  if [ -n "$alert" ]; then
    report Problème Sauvegardes "$alert" "$advice"
  elif same_disk "$(backup_setting GADIA_BACKUP)"; then
    report Attention Sauvegardes "elles sont sur le disque de ce serveur, et seraient perdues avec lui" "Choisissez un autre endroit : gadia backup --to <destination>"
  else
    report OK Sauvegardes "la dernière date du $(backup_summary)"
  fi
  if [ -n "$cleanup" ]; then
    report Attention "Anciennes sauvegardes" "elles n'ont pas pu être supprimées : $cleanup" "Vérifiez que Gadia a le droit de supprimer dans la destination."
  fi
  if [ -f "$BACKUP_FILE" ] && has_systemd && ! systemctl is-active --quiet gadia-backup.timer; then
    report Attention "Sauvegarde automatique" "elle est arrêtée" "sudo systemctl enable --now gadia-backup.timer"
  fi
}
