# shellcheck shell=bash disable=SC2016,SC2034,SC2154
# Restoration, used by the "gadia" command. Everything is loaded next to the
# data in place, which is only exchanged at the end.
#
# $RESTORE_STATE tells what an interruption left:
#   new        a server without data, whose restoration is not finished
#   swapping   the exchange is not finished: go back to the former data
#   starting   the exchange is finished: only the start is missing
#   committed  only the former data is left to remove
RESTORE_STATE=$GADIA_DIR/restore.state

restore_state() { cat "$RESTORE_STATE" 2>/dev/null || true; }
set_restore_state() {
  echo "$1" >"$RESTORE_STATE.new"
  mv "$RESTORE_STATE.new" "$RESTORE_STATE"
}

# The databases cannot be exchanged from the one that is exchanged
admin() { database psql -qU gadia -d postgres -v ON_ERROR_STOP=1 "$@"; }
has_database() { [ "$(admin -Atc "select 1 from pg_database where datname = '$1'")" = 1 ]; }
disconnect() {
  admin -c "select pg_terminate_backend(pid) from pg_stat_activity where datname like 'gadia%' and pid <> pg_backend_pid()" >/dev/null
}

# The server keeps the password of its first start: it follows the settings
set_password() {
  local password
  password=$(setting DB_PASSWORD)
  printf "alter role gadia password '%s'" "${password//\'/\'\'}" | admin >/dev/null
}

in_volume() { helper -v "${PROJECT}_files:/data" "cd /data; $1"; }

swap() {
  compose stop web worker || return 1
  if [ -f "$ENV_FILE" ]; then cp -p "$ENV_FILE" "$ENV_FILE.previous"; fi
  set_restore_state swapping
  disconnect || return 1
  admin -1 -c 'alter database gadia rename to gadia_previous' -c 'alter database gadia_restored rename to gadia' || return 1
  if [ "$storage" != s3 ]; then
    in_volume 'mv files files.previous; mv files.restored files' || return 1
  fi
  mv "$ENV_FILE.restored" "$ENV_FILE"
  set_password || return 1
  set_restore_state starting
}

# Works from any point of the exchange, and as many times as needed
roll_back() {
  set_restore_state swapping
  compose stop web worker migrate || true
  compose up -d --wait --wait-timeout "$TIMEOUT" db || die "la base de données ne démarre pas. La cause est dans : gadia logs db"
  if has_database gadia_previous; then
    disconnect
    if has_database gadia; then
      admin -1 -c 'alter database gadia rename to gadia_restored' -c 'alter database gadia_previous rename to gadia'
    else
      admin -c 'alter database gadia_previous rename to gadia'
    fi
  fi || die "la base précédente n'a pas pu être remise en place. Lancez : gadia start"
  in_volume 'if [ -d files.previous ]; then rm -rf files.restored; [ ! -d files ] || mv files files.restored; mv files.previous files; fi' ||
    die "les fichiers précédents n'ont pas pu être remis en place. Lancez : gadia start"
  if [ -f "$ENV_FILE.previous" ]; then mv "$ENV_FILE.previous" "$ENV_FILE"; fi
  set_password || die "le mot de passe de la base n'a pas pu être remis en place. Lancez : gadia start"
  if [ -n "${fresh:-}" ]; then set_restore_state new; else rm -f "$RESTORE_STATE"; fi
  forget_restored
}

forget_restored() {
  admin -c 'drop database if exists gadia_restored with (force)' >/dev/null 2>&1 || true
  in_volume 'rm -rf files.restored' >/dev/null 2>&1 || true
  rm -f "$ENV_FILE.restored"
}

# Gadia works with the restored data: the former one is not needed any more
commit() {
  set_restore_state committed
  admin -c 'drop database if exists gadia_previous with (force)' >/dev/null &&
    in_volume 'rm -rf files.previous files.restored' ||
    die "les données précédentes n'ont pas pu être supprimées. Lancez : gadia start"
  rm -f "$ENV_FILE.previous" "$RESTORE_STATE"
}

# recover: ends what an interruption left, with the lock held
recover() {
  local fresh=''
  clean_tools
  case "$(restore_state)" in
    swapping)
      say "Une restauration a été interrompue : retour aux données précédentes."
      roll_back
      ;;
    starting)
      say "Une restauration a été interrompue juste avant la fin : Gadia la termine."
      start
      commit
      ;;
    committed)
      compose up -d --wait --wait-timeout "$TIMEOUT" db || true
      commit
      ;;
  esac
}

check_restored() {
  case "$(restore_state)" in
    '') ;;
    new) die "la restauration de ce serveur n'est pas terminée. Relancez : gadia restore" ;;
    *) die "une restauration a été interrompue. Lancez d'abord : gadia start" ;;
  esac
}

json_field() { sed -n "s/.*\"$1\":\"\{0,1\}\([^\",}]*\).*/\1/p"; }

find_image() {
  docker image inspect "$1" >/dev/null 2>&1 || docker pull -q "$1" >/dev/null 2>&1 ||
    die "l'image $1 est introuvable. Indiquez-en une autre avec --image."
}

read_manifest() {
  manifest=$(restic_run dump "$1" --tag gadia --no-lock /backup/manifest.json 2>/dev/null) ||
    die "la sauvegarde est introuvable dans la destination${2:+ : $2}."
}

choose_snapshot() {
  local list count
  list=$(list_backups) || die "les sauvegardes n'ont pas pu être lues."
  if [ -n "$snapshot" ]; then
    list=$(printf '%s\n' "$list" | grep "^$snapshot  ") || die "la sauvegarde $snapshot est introuvable. Pour voir la liste : gadia backup --list"
  elif [ -z "$yes" ]; then
    # The latest first
    list=$(printf '%s\n' "$list" | tail -20 | awk '{ line[NR] = $0 } END { for (i = NR; i > 0; i--) print line[i] }')
    count=$(printf '%s\n' "$list" | wc -l)
    say "Sauvegardes :"
    printf '%s\n' "$list" | awk '{ n = NR; $1 = ""; printf "  %2d. %s\n", n, $0 }'
    while :; do
      ask "Votre choix" 1
      if [[ $answer =~ ^[1-9][0-9]?$ ]] && [ "$answer" -le "$count" ]; then break; fi
    done
    list=$(printf '%s\n' "$list" | sed -n "${answer}p")
  else
    list=$(printf '%s\n' "$list" | tail -1)
  fi
  snapshot=${list%%  *}
  size_mb=$(printf '%s\n' "$list" | sed 's/.*  \([0-9]*\) Mo$/\1/')
  snapshot_date=$(printf '%s\n' "$list" | sed 's/^[^ ]*  \(.*\)  version .*/\1/')
}

# open_backups <destination or nothing>
open_backups() {
  local key=${RESTIC_PASSWORD:-}
  if [ -z "$1" ]; then
    [ -f "$BACKUP_FILE" ] || die "indiquez où sont les sauvegardes avec --from."
  elif [ -n "$key" ] || [ "$1" != "$(backup_setting GADIA_BACKUP)" ]; then
    check_destination "$1"
    case "$1" in /*) [ -d "$1" ] || die "le dossier $1 est introuvable." ;; esac
    [ -n "$key" ] || key=$(backup_setting RESTIC_PASSWORD)
    if [ -z "$key" ]; then
      [ -z "$yes" ] || die "donnez la clé de récupération dans la variable RESTIC_PASSWORD."
      ask_secret "Clé de récupération (elle ne s'affiche pas)"
      key=$answer
    fi
    on_exit "rm -f '$GADIA_DIR/restore.env'"
    write_access "$GADIA_DIR/restore.env" "$1" "$(format_key "$key")"
    backup_env=$GADIA_DIR/restore.env
    prepare_ssh "$1"
  fi
  find_repository
  case $repository in
    ready) ;;
    new) die "il n'y a pas de sauvegarde de Gadia dans $(backup_setting GADIA_BACKUP)." ;;
    missing) die "le dossier $(backup_setting GADIA_BACKUP) est introuvable." ;;
    locked) die "la clé de récupération n'est pas la bonne." ;;
    *) unreachable ;;
  esac
}

confirm_restore() {
  if [ -n "$existing" ]; then
    warn "les données actuelles de $domain seront remplacées par celles du $snapshot_date."
    if [ -n "$yes" ]; then
      [ -n "$replace" ] || die "pour remplacer les données de ce serveur sans question, ajoutez --replace."
    else
      say "Pour les garder, arrêtez-vous ici et lancez d'abord : gadia backup"
      ask "Pour confirmer, tapez $domain" ""
      [ "$(lower "$answer")" = "$domain" ] || die "restauration annulée, rien n'a changé."
    fi
  elif [ -z "$replace" ] && [ -z "$yes" ]; then
    say "Si ce serveur remplace l'ancien, il continuera ses sauvegardes au même endroit. L'ancien ne doit alors plus servir."
    while :; do
      ask "Ce serveur remplace-t-il l'ancien ? (oui/non)" non
      case "$(lower "$answer")" in oui | o) replace=1 && break ;; non | n) break ;; esac
    done
  fi
}

# Reads the backup entirely, without touching anything in place
fetch_backup() {
  helper 'cd /backup && rm -rf config database.dump manifest.json' || die "la restauration n'a pas pu être préparée."
  restic_try restore "$snapshot:/backup" --no-lock --target /backup --exclude /data ||
    die "la sauvegarde est abîmée ou illisible : $reason"
  helper -e "expected=$(printf '%s' "$manifest" | json_field sha256)" \
    '[ "$(sha256sum /backup/database.dump | cut -d" " -f1)" = "$expected" ]' ||
    die "la sauvegarde est abîmée : la base ne correspond pas à son empreinte."
  mkdir -p "$GADIA_DIR/restore"
  chmod 700 "$GADIA_DIR/restore"
  helper 'tar -C /backup/config -cf - .' | (umask 077 && tar -C "$GADIA_DIR/restore" -xf -) ||
    die "les réglages de la sauvegarde n'ont pas pu être lus."
}

load_backup() {
  compose up -d --wait --wait-timeout "$TIMEOUT" db || die "la base de données ne démarre pas. La cause est dans : gadia logs db"
  forget_restored
  admin -c 'create database gadia_restored' || die "la base n'a pas pu être préparée."
  helper 'cat /backup/database.dump' |
    database pg_restore -U gadia -d gadia_restored --exit-on-error --single-transaction --no-owner ||
    die "la base de la sauvegarde n'a pas pu être chargée."
  if [ "$storage" = s3 ]; then return 0; fi
  restic_options=(-v "${PROJECT}_files:/backup/data")
  restic_try restore "$snapshot:/backup/data/files" --no-lock --target /backup/data/files.restored ||
    die "les fichiers de la sauvegarde n'ont pas pu être lus : $reason"
  restic_options=()
  in_volume 'mkdir -p files.restored; chown 1000:1000 files.restored; chmod 755 files.restored' ||
    die "les fichiers n'ont pas pu être préparés."
}

# Before the exchange, a failure only leaves copies to remove
abandon() {
  clean_staging
  rm -rf "$GADIA_DIR/restore"
  case "$(restore_state)" in '' | new) if [ -n "${loading:-}" ]; then forget_restored; fi ;; esac
}

restore() {
  local from='' snapshot='' given='' replace='' yes='' existing='' fresh='' loading=''
  local manifest='' storage postgres size_mb='' snapshot_date='' target base restart_caddy=''
  # Used by the functions of the installation
  image='' domain='' https='' cert='' key='' http_port='' https_port='' local_port=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --yes) yes=1 && shift && continue ;;
      --replace) replace=1 && shift && continue ;;
      --from | --snapshot | --image) [ $# -ge 2 ] || misuse "il manque une valeur après $1" ;;
      *) misuse "option inconnue : $1" ;;
    esac
    case "$1" in
      --from) from=$2 ;;
      --snapshot) snapshot=$2 ;;
      --image) given=$2 ;;
    esac
    shift 2
  done
  [ ! -f "$ENV_FILE" ] || check_settings
  [ -n "$from" ] || [ -f "$BACKUP_FILE" ] || die "indiquez où sont les sauvegardes avec --from."
  mkdir -p "$GADIA_DIR" 2>/dev/null && [ -w "$GADIA_DIR" ] || die "$GADIA_DIR n'est pas modifiable. Relancez la commande avec sudo."
  lock
  if [ "$(restore_state)" != new ]; then
    recover
    if docker volume inspect "${PROJECT}_db" >/dev/null 2>&1; then existing=1; fi
  fi
  [ -n "$existing" ] || fresh=1
  [ -f "$GADIA_DIR/compose.yml" ] || write_files
  docker volume create "${PROJECT}_backup" >/dev/null
  # Shell variables of this function are still there when it dies
  on_exit abandon

  say "Lecture des sauvegardes…"
  open_backups "$from"
  read_manifest latest
  image=${given:-$(printf '%s' "$manifest" | json_field image)}
  find_image "$image"
  choose_snapshot
  read_manifest "$snapshot" "$snapshot"
  [ "$(printf '%s' "$manifest" | json_field format)" = 1 ] ||
    die "cette sauvegarde vient d'une version plus récente de Gadia. Utilisez la commande gadia de cette version."
  postgres=$(printf '%s' "$manifest" | json_field postgres)
  [ "$postgres" -le "$(postgres_version)" ] ||
    die "cette sauvegarde vient de PostgreSQL $postgres, plus récent que celui de cette version de Gadia."
  storage=$(printf '%s' "$manifest" | json_field storage)
  image=${given:-$(printf '%s' "$manifest" | json_field image)}
  find_image "$image"
  if [ -f "$ENV_FILE" ] && [ -n "$existing" ]; then
    domain=$(setting GADIA_DOMAIN)
    confirm_restore
  elif [ -n "$existing" ]; then
    domain="ce serveur"
    if [ -z "$yes" ]; then domain=remplacer; fi
    confirm_restore
  else
    confirm_restore
  fi
  [ "$(free_kb "$GADIA_DIR")" -ge $(((2 * size_mb + 1024) * 1024)) ] ||
    die "il n'y a pas assez de place sur le disque. Il faut $((2 * size_mb / 1024 + 1)) Go libres."
  if [ "$storage" = s3 ]; then
    warn "les fichiers de l'établissement sont dans S3 : ils ne sont pas restaurés, et ce serveur utilisera les mêmes que l'ancien."
  fi

  say "Lecture de la sauvegarde du ${snapshot_date}…"
  fetch_backup
  # The address and the ports belong to the server, everything else to the data
  base=$GADIA_DIR/restore/gadia.env
  if [ -f "$ENV_FILE" ] && [ -n "$existing" ]; then target=$ENV_FILE; else target=$base; fi
  domain=$(ENV_FILE=$target setting GADIA_DOMAIN)
  https=$(ENV_FILE=$target setting GADIA_HTTPS)
  http_port=${GADIA_HTTP_PORT:-$(ENV_FILE=$target setting GADIA_HTTP_PORT)}
  https_port=${GADIA_HTTPS_PORT:-$(ENV_FILE=$target setting GADIA_HTTPS_PORT)}
  local_port=${GADIA_LOCAL_PORT:-$(ENV_FILE=$target setting GADIA_LOCAL_PORT)}
  if [ "$target" = "$base" ]; then
    check_server
    if [ -f "$GADIA_DIR/restore/certs/cert.pem" ]; then
      cp -p "$GADIA_DIR/restore/certs/"*.pem "$GADIA_DIR/certs/"
      restart_caddy=1
    fi
    if [ -f "$GADIA_DIR/restore/compose.override.yml" ] && [ ! -f "$GADIA_DIR/compose.override.yml" ]; then
      cp "$GADIA_DIR/restore/compose.override.yml" "$GADIA_DIR/"
    fi
    if [ -n "$fresh" ]; then set_restore_state new; fi
    write_settings "$base" "$ENV_FILE"
  fi
  say "Téléchargement des composants manquants…"
  pull_components
  # Creates the volumes and the networks. Nothing changes for those in place.
  if [ -n "$fresh" ]; then compose create || die "Gadia n'a pas pu être préparé."; fi

  say "Chargement des données…"
  loading=1
  load_backup
  write_settings "$base" "$ENV_FILE.restored"

  say "Mise en place…"
  if ! (swap) || ! (start); then
    say "La restauration a échoué : retour aux données précédentes."
    roll_back
    if [ -z "$fresh" ]; then (start) || true; fi
    die "la restauration a échoué, la cause est ci-dessus. Les données précédentes sont de nouveau en place."
  fi
  commit
  link_command

  if [ -n "$fresh" ] && [ -n "$replace" ] && [ "$backup_env" != "$BACKUP_FILE" ]; then
    mv "$backup_env" "$BACKUP_FILE"
    backup_env=$BACKUP_FILE
    schedule_backups
    say "Les sauvegardes continuent dans $(backup_setting GADIA_BACKUP). Ne remettez pas l'ancien serveur en marche."
  fi
  [ -f "$BACKUP_FILE" ] || warn "ce serveur n'est pas sauvegardé. Pour choisir où : gadia backup --to <destination>"
  say "Restauration terminée : les données sont celles du $snapshot_date."
}
