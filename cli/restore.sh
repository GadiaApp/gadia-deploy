# shellcheck shell=bash disable=SC2016,SC2034,SC2154
# Restoration, used by the "gadia" command. Everything is loaded next to the
# data in place, which is only exchanged at the end.
#
# The step in $RESTORE_STATE tells what an interruption left:
#   new        a server without data, whose restoration is not finished
#   lost       a server whose settings are lost, but not its database
#   swapping   the exchange is not finished: go back to the former data
#   starting   the exchange is finished: only the start is missing
#   committed  only the former data is left to remove
# With $origin (new, lost or nothing): the step to go back to, and $adopt: the
# server replaces the former one. $override: compose.override.yml comes from the
# backup. $kind: "update" or "reset" when it is not a restoration.
RESTORE_STATE=$GADIA_DIR/restore.state
RESTORE_ENV=$GADIA_DIR/restore.env
origin='' adopt='' override='' kind=''

restore_step() {
  local step=''
  if [ -e "$RESTORE_STATE" ]; then
    step=$(sed -n 's/^step=//p' "$RESTORE_STATE")
    case "$step" in new | lost | swapping | starting | committed) say "$step" ;; *) say unknown ;; esac
  elif [ -e "$ENV_FILE.previous" ]; then
    # Only there between the exchange and its end
    say unknown
  fi
}

flush() { sync "$1" 2>/dev/null || sync; }

# On the disk before anything depends on it. Fails when the disk is full.
set_step() {
  printf 'step=%s\norigin=%s\nadopt=%s\noverride=%s\nkind=%s\n' "$1" "$origin" "$adopt" "$override" "$kind" 2>/dev/null >"$RESTORE_STATE.new" || return 1
  flush "$RESTORE_STATE.new"
  mv "$RESTORE_STATE.new" "$RESTORE_STATE" || return 1
  flush "$GADIA_DIR"
}

read_restore() {
  origin='' adopt='' override='' kind=''
  [ -f "$RESTORE_STATE" ] || return 0
  origin=$(sed -n 's/^origin=//p' "$RESTORE_STATE")
  adopt=$(sed -n 's/^adopt=//p' "$RESTORE_STATE")
  override=$(sed -n 's/^override=//p' "$RESTORE_STATE")
  kind=$(sed -n 's/^kind=//p' "$RESTORE_STATE")
}

operation() { case "$kind" in update) say "mise à jour" ;; reset) say réinitialisation ;; *) say restauration ;; esac; }
operation_command() { if [ "$kind" = update ]; then say update; else say restore; fi; }

# The databases cannot be exchanged from the one that is exchanged
admin() { database psql -qU gadia -d postgres -v ON_ERROR_STOP=1 "$@"; }
# An error is never taken for an absence
has_database() {
  local found
  found=$(admin -Atc "select count(*) from pg_database where datname = '$1'") ||
    die "la base de données ne répond pas. Lancez : gadia start"
  [ "$found" = 1 ]
}
disconnect() {
  admin -c "select pg_terminate_backend(pid) from pg_stat_activity where (datname like 'gadia%' or query like 'create database gadia%') and pid <> pg_backend_pid()" >/dev/null
}

# The server keeps the password of its first start: it follows the settings
set_password() {
  local password
  password=$(setting DB_PASSWORD)
  printf "alter role gadia password '%s'" "${password//\'/\'\'}" | admin >/dev/null
}

in_volume() { helper -v "${PROJECT}_files:/data" "cd /data; $1"; }

# Every step is checked here: "set -e" does nothing in a tested function
swap() {
  compose stop web worker || return 1
  set_step swapping || {
    warn "l'avancement n'a pas pu être écrit. Le disque est peut-être plein."
    return 1
  }
  cp -p "$ENV_FILE" "$ENV_FILE.previous.new" || return 1
  flush "$ENV_FILE.previous.new"
  mv "$ENV_FILE.previous.new" "$ENV_FILE.previous" || return 1
  disconnect || return 1
  admin -1 -c 'alter database gadia rename to gadia_previous' -c 'alter database gadia_restored rename to gadia' || return 1
  if [ "$storage" != s3 ]; then
    in_volume 'mv files files.previous; mv files.restored files; sync' || return 1
  fi
  mv "$ENV_FILE.restored" "$ENV_FILE" || return 1
  if [ -d "$UPDATE_DIR" ]; then
    save_program && write_program "$UPDATE_DIR" || return 1
  fi
  flush "$GADIA_DIR"
  set_password || return 1
  set_step starting
}

# Works from any point of the exchange, and as many times as needed
roll_back() {
  local again="Rien n'est perdu. Une fois la cause réglée, lancez : gadia $(operation_command) --cancel"
  [ "$(restore_step)" = swapping ] || set_step swapping ||
    die "l'avancement n'a pas pu être écrit dans $GADIA_DIR. Le disque est peut-être plein. $again"
  # First, since the former version comes with its own files for Compose
  if [ -d "$GADIA_DIR/program.previous" ]; then
    write_program "$GADIA_DIR/program.previous" || die "les fichiers de la version précédente n'ont pas pu être remis en place. $again"
  fi
  if [ "$(setting GADIA_HTTPS)" != proxy ] && { [ "$kind" = update ] || [ -d "$GADIA_DIR/program.previous" ]; }; then restart_caddy=1; fi
  compose stop web worker migrate || true
  compose up -d --wait --wait-timeout "$TIMEOUT" db || die "la base de données ne démarre pas. $again"
  if has_database gadia_previous; then
    disconnect || die "la base de données ne répond pas. $again"
    if has_database gadia; then
      admin -1 -c 'alter database gadia rename to gadia_restored' -c 'alter database gadia_previous rename to gadia'
    else
      admin -c 'alter database gadia_previous rename to gadia'
    fi || die "la base précédente n'a pas pu être remise en place. $again"
  fi
  in_volume 'if [ -d files.previous ]; then rm -rf files.restored; [ ! -d files ] || mv files files.restored; mv files.previous files; sync; fi' ||
    die "les fichiers précédents n'ont pas pu être remis en place. $again"
  if [ -f "$ENV_FILE.previous" ]; then
    mv "$ENV_FILE.previous" "$ENV_FILE" || die "les réglages précédents n'ont pas pu être remis en place. $again"
  fi
  if [ "$origin" != lost ]; then
    set_password || die "le mot de passe de la base n'a pas pu être remis en place. $again"
  fi
  forget_restored
  rm -rf "$GADIA_DIR/program.previous" "$UPDATE_DIR"
  if [ -n "$origin" ]; then set_step "$origin" || die "l'avancement n'a pas pu être écrit. $again"; else rm -f "$RESTORE_STATE"; fi
}

forget_restored() {
  forget_restored_data
  rm -f "$ENV_FILE.restored"
}

forget_restored_data() {
  admin -c 'drop database if exists gadia_restored with (force)' >/dev/null 2>&1 || true
  in_volume 'rm -rf files.restored' >/dev/null 2>&1 || true
}

# Gadia works with the restored data: the former one is not needed any more
commit() {
  set_step committed || die "l'avancement n'a pas pu être écrit dans $GADIA_DIR. Libérez de la place, puis lancez : gadia start"
  admin -c 'drop database if exists gadia_previous with (force)' >/dev/null &&
    in_volume 'rm -rf files.previous files.restored' ||
    die "les données précédentes n'ont pas pu être supprimées. Lancez : gadia start"
  if [ -n "$adopt" ] && [ -f "$RESTORE_ENV" ]; then
    # The latest backup is the one of the former server
    grep -q '^GADIA_CLAIM=' "$RESTORE_ENV" || echo GADIA_CLAIM=1 >>"$RESTORE_ENV"
    mv "$RESTORE_ENV" "$BACKUP_FILE"
    backup_env=$BACKUP_FILE
    schedule_backups
    say "Les sauvegardes continuent dans $(backup_setting GADIA_BACKUP). Ne remettez pas l'ancien serveur en marche."
  fi
  if [ "$kind" = update ]; then finish_update; fi
  rm -rf "$GADIA_DIR/restore" "$GADIA_DIR/program.previous" "$UPDATE_DIR"
  rm -f "$RESTORE_ENV" "$ENV_FILE.previous"
  rm -f "$RESTORE_STATE"
  link_command
  [ -f "$BACKUP_FILE" ] || warn "ce serveur n'est pas sauvegardé. Pour choisir où : gadia backup --to <destination>"
}

# recover: ends what an interruption left, with the lock held
recover() {
  local step
  clean_tools
  step=$(restore_step)
  read_restore
  case "$step" in
    swapping)
      say "Une $(operation) a été interrompue : retour aux données précédentes."
      roll_back
      ;;
    starting)
      say "Une $(operation) a été interrompue juste avant la fin : Gadia la termine."
      [ "$(setting GADIA_HTTPS)" = proxy ] || restart_caddy=1
      if [ "$kind" = update ]; then
        (start) || die "la nouvelle version de Gadia ne démarre pas. Pour revenir à la précédente : gadia update --cancel"
      fi
      if [ "$kind" = reset ]; then
        (start) || die "Gadia ne démarre pas sans données. Pour revenir aux données précédentes : gadia restore --cancel"
      fi
      [ -n "$kind" ] || (start) || die "Gadia ne démarre pas avec les données restaurées. Pour essayer une autre version : gadia restore --image <image>. Pour revenir aux données précédentes : gadia restore --cancel"
      commit
      ;;
    committed)
      compose up -d --wait --wait-timeout "$TIMEOUT" db || true
      commit
      ;;
    unknown)
      die "une restauration a été interrompue et son avancement est perdu. Pour revenir aux données précédentes : gadia restore --cancel. Pour garder les données actuelles, supprimez $RESTORE_STATE et $ENV_FILE.previous"
      ;;
  esac
}

# A new server must not keep the secrets of the school. Its volumes are only
# removed when nothing was ever written there.
clean_new_server() {
  local tables files
  if [ -f "$ENV_FILE" ]; then
    tables=$(database psql -U gadia -d gadia -Atc "select count(*) from pg_tables where schemaname = 'public'" 2>/dev/null) || tables=unknown
    files=$(in_volume 'find files -type f 2>/dev/null | head -1') || files=unknown
    if [ "$tables" = 0 ] && [ -z "$files" ]; then
      compose down -v --remove-orphans || die "les conteneurs n'ont pas pu être supprimés. Relancez : gadia restore --cancel"
    else
      # Not started yet, there is no database to look at: nothing to remove
      if [ -n "$(docker volume ls -q --filter "name=^${PROJECT}_db$")" ] || [ "$tables" != unknown ]; then
        die "ce serveur a des données, ou sa base ne répond pas : rien n'a été supprimé. Démarrez la base avec docker start $PROJECT-db-1, puis relancez gadia restore --cancel"
      fi
    fi
  fi
  # With the copy of the backup, which holds the same secrets
  docker volume rm -f "${PROJECT}_backup" "${PROJECT}_backup-cache" >/dev/null ||
    die "la copie de la sauvegarde n'a pas pu être supprimée. Relancez : gadia restore --cancel"
  rm -f "$ENV_FILE" "$ENV_FILE.new" "$ENV_FILE".restored* "$ENV_FILE".previous* "$RESTORE_STATE.new" "$GADIA_DIR"/certs/*.pem
  if [ -n "$override" ]; then rm -f "$GADIA_DIR/compose.override.yml"; fi
}

# "gadia restore --cancel"
cancel_restore() {
  local step
  clean_tools
  step=$(restore_step)
  read_restore
  case "$step" in
    '') die "il n'y a rien à annuler." ;;
    committed) die "la $(operation) est terminée. Lancez : gadia start" ;;
    starting | swapping | unknown)
      if [ -z "$yes" ] && [ "$step" != swapping ]; then
        warn "ce qui a été enregistré dans Gadia depuis cette $(operation) sera perdu."
        ask "Revenir aux données précédentes ? (oui/non)" non
        case "$(lower "$answer")" in oui | o) ;; *) die "rien n'a changé. Pour annuler, répondez oui." ;; esac
      fi
      roll_back
      ;;
  esac
  clean_staging
  rm -rf "$GADIA_DIR/restore"
  rm -f "$RESTORE_ENV"
  case "$origin$step" in
    new*)
      clean_new_server
      rm -f "$RESTORE_STATE"
      say "Restauration annulée. Ce serveur n'a pas de données : lancez gadia install, ou de nouveau gadia restore."
      ;;
    lost*)
      rm -f "$ENV_FILE" "$RESTORE_STATE"
      say "Restauration annulée. Remettez $ENV_FILE en place, ou lancez de nouveau gadia restore."
      ;;
    *)
      say "Les données précédentes sont de nouveau en place."
      start
      ;;
  esac
}

check_restored() {
  case "$(restore_step)" in
    '') ;;
    new | lost) die "la restauration de ce serveur n'est pas terminée. Relancez gadia restore, ou annulez-la : gadia restore --cancel" ;;
    *) die "une restauration, une mise à jour ou une réinitialisation a été interrompue. Lancez d'abord : gadia start" ;;
  esac
}

json_field() { sed -n "s/.*\"$1\":\"\{0,1\}\([^\",}]*\).*/\1/p"; }

# The backup alone cannot bring a program from another place on this server
allow_image() {
  [ -z "$given" ] && ! is_official "$image" && ! docker image inspect "$image" >/dev/null 2>&1 || return 0
  die "cette sauvegarde utilise une image qui n'est pas publiée par Gadia, et que ce serveur n'a pas : $image. Si vous lui faites confiance, ajoutez --image $image"
}

read_manifest() {
  local errors
  manifest=$(restic_run dump "$1" --tag gadia --no-lock /backup/manifest.json 2>/dev/null) && [ -n "$manifest" ] || {
    errors=$(restic_run dump "$1" --tag gadia --no-lock /backup/manifest.json 2>&1 >/dev/null) || true
    case "$errors" in
      *"no snapshot"* | *"no matching"*) die "il n'y a pas de sauvegarde de Gadia dans cette destination." ;;
      *) die "la sauvegarde est abîmée ou illisible : $(printf '%s\n' "$errors" | grep -E 'Fatal|rror' | tail -1 | cut -c1-300)" ;;
    esac
  }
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

ask_key() {
  asked=1
  [ -z "$yes" ] || die "donnez la clé de récupération dans la variable RESTIC_PASSWORD."
  ask_secret "Clé de récupération (elle ne s'affiche pas)"
  key=$answer
}

# open_backups <destination or nothing>
open_backups() {
  local key=${RESTIC_PASSWORD:-} asked=''
  if [ -z "$1" ]; then
    [ -f "$BACKUP_FILE" ] || die "indiquez où sont les sauvegardes avec --from."
  elif [ -n "$key" ] || [ "$1" != "$(backup_setting GADIA_BACKUP)" ]; then
    check_destination "$1"
    case "$1" in /*) [ -d "$1" ] || die "le dossier $1 est introuvable." ;; esac
    if [ -n "$key" ]; then asked=1; else key=$(backup_setting RESTIC_PASSWORD); fi
    if [ -z "$key" ]; then ask_key; fi
    on_exit "rm -f '$RESTORE_ENV'"
    write_access "$RESTORE_ENV" "$1" "$(format_key "$key")"
    backup_env=$RESTORE_ENV
    prepare_ssh "$1"
  fi
  find_repository
  # The key of this server is not the one of these backups
  if [ $repository = locked ] && [ -n "$1" ] && [ -z "$asked" ]; then
    ask_key
    write_access "$RESTORE_ENV" "$1" "$(format_key "$key")"
    backup_env=$RESTORE_ENV
    find_repository
  fi
  case $repository in
    ready) ;;
    new) die "il n'y a pas de sauvegarde de Gadia dans $(backup_setting GADIA_BACKUP)." ;;
    missing) die "le dossier $(backup_setting GADIA_BACKUP) est introuvable." ;;
    locked) die "la clé de récupération n'est pas la bonne." ;;
    *) unreachable ;;
  esac
}

confirm_restore() {
  local word=$domain
  if [ "$origin" != new ]; then
    # The settings may be lost
    [ -n "$word" ] || word=remplacer
    warn "les données actuelles de ce serveur${domain:+ ($domain)} seront remplacées par celles du $snapshot_date."
    if [ -n "$yes" ]; then
      [ -n "$replace" ] || die "pour remplacer les données de ce serveur sans question, ajoutez --replace."
    else
      say "Pour les garder, arrêtez-vous ici et lancez d'abord : gadia backup"
      ask "Pour confirmer, tapez $word" ""
      [ "$(lower "$answer")" = "$word" ] || die "restauration annulée, rien n'a changé."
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

# A backup may be old, or come from another server: nobody stays signed in, and
# no link already sent works. The backups made before the accounts do not have
# these tables. Same list in helm/gadia/files/restore-load.sh.
close_sessions() {
  database psql -qU gadia -d gadia_restored -v ON_ERROR_STOP=1 -1 <<'END'
do $$
declare
  name text;
begin
  foreach name in array array['unfinished_sign_ins', 'password_resets', 'email_checks', 'sessions'] loop
    if to_regclass('public.' || name) is not null then
      execute format('delete from public.%I', name);
    end if;
  end loop;
end $$;
END
}

load_backup() {
  compose up -d --wait --wait-timeout "$TIMEOUT" db || die "la base de données ne démarre pas. La cause est dans : gadia logs db"
  forget_restored
  if has_database gadia_previous || ! in_volume '[ ! -e files.previous ]'; then
    die "des données d'une ancienne restauration existent encore (base gadia_previous, dossier files.previous). Vérifiez-les, puis supprimez-les."
  fi
  if [ "$origin" = new ] && [ "$(database psql -U gadia -d gadia -Atc "select count(*) from pg_tables where schemaname = 'public'")" != 0 ]; then
    die "ce serveur a déjà des données dans sa base. Rien n'a changé."
  fi
  admin -c 'create database gadia_restored' || die "la base n'a pas pu être préparée."
  helper 'cat /backup/database.dump' |
    database pg_restore -U gadia -d gadia_restored --exit-on-error --single-transaction --no-owner ||
    die "la base de la sauvegarde n'a pas pu être chargée."
  close_sessions || die "les sessions de la sauvegarde n'ont pas pu être fermées."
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
  case "$(restore_step)" in
    '' | new | lost)
      rm -rf "$GADIA_DIR/restore" "$UPDATE_DIR"
      if [ -n "${loading:-}" ]; then forget_restored; fi
      ;;
  esac
}

# Leaves in $origin what this server is, whatever its files or volumes are named
find_origin() {
  local step
  step=$(restore_step)
  read_restore
  adopt=''
  case "$step" in
    new) origin=new ;;
    lost)
      origin=lost
      rm -f "$ENV_FILE"
      ;;
    *)
      origin=
      if [ ! -f "$ENV_FILE" ]; then
        origin=new
        if docker volume inspect "${PROJECT}_db" >/dev/null 2>&1 ||
          [ -n "$(docker ps -aq --filter "label=com.docker.compose.project=$PROJECT")" ]; then
          origin=lost
        fi
      fi
      ;;
  esac
}

# The files of a school in S3 are not in the backup. Two servers that use the
# same ones would erase them for each other.
check_storage() {
  local name
  [ "$storage" = s3 ] || return 0
  if [ -z "$origin" ]; then
    for name in STORAGE_DISK S3_BUCKET S3_ENDPOINT; do
      [ "$(setting $name)" = "$(ENV_FILE=$base setting $name)" ] ||
        die "les fichiers de cette sauvegarde sont dans le stockage S3 d'un autre serveur. Les partager pourrait les détruire."
    done
  fi
  warn "les fichiers de l'établissement sont dans S3 : ils ne sont pas restaurés, et ce serveur utilise ceux qui s'y trouvent."
}

restore() {
  local from='' snapshot='' given='' replace='' yes='' cancel='' loading='' step
  local manifest='' storage postgres size_mb='' snapshot_date='' target base restart_caddy=''
  # Used by the functions of the installation
  image='' domain='' https='' cert='' key='' http_port='' https_port='' local_port=''
  while [ $# -gt 0 ]; do
    case "$1" in
      --yes) yes=1 && shift && continue ;;
      --replace) replace=1 && shift && continue ;;
      --cancel) cancel=1 && shift && continue ;;
      --skip-signature) skip_signature=1 && shift && continue ;;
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
  step=$(restore_step)
  if [ -z "$cancel" ] && [ "$step" != starting ]; then
    [ -n "$from" ] || [ -f "$BACKUP_FILE" ] || die "indiquez où sont les sauvegardes avec --from."
  fi
  mkdir -p "$GADIA_DIR" 2>/dev/null && [ -w "$GADIA_DIR" ] || die "$GADIA_DIR n'est pas modifiable. Relancez la commande avec sudo."
  lock
  if [ -n "$cancel" ]; then
    cancel_restore
    return 0
  fi
  read_restore
  if [ "$step" = starting ] && [ -z "$kind" ]; then
    if [ -n "$given" ]; then
      get_image "$given"
      given=$image_name
      extract_program "$given" "$UPDATE_DIR" || die "l'image $given ne contient pas les fichiers de Gadia."
      [ "$(GADIA_DIR=$UPDATE_DIR/compose postgres_version)" = "$(postgres_version)" ] ||
        die "cette version utilise un autre PostgreSQL. Rien n'a changé."
      write_program "$UPDATE_DIR" || die "les fichiers de Gadia n'ont pas pu être écrits dans $GADIA_DIR."
      rm -rf "$UPDATE_DIR"
      (umask 077 && sed "s|^GADIA_IMAGE=.*|GADIA_IMAGE=$given|" "$ENV_FILE" >"$ENV_FILE.new") && mv "$ENV_FILE.new" "$ENV_FILE" ||
        die "la version n'a pas pu être changée dans $ENV_FILE."
    fi
    recover
    say "Restauration terminée."
    return 0
  fi
  recover
  find_origin
  kind=
  docker volume create "${PROJECT}_backup" >/dev/null
  on_exit abandon

  say "Lecture des sauvegardes…"
  open_backups "$from"
  read_manifest latest
  image=${given:-$(printf '%s' "$manifest" | json_field image)}
  allow_image
  get_image "$image"
  image=$image_name
  choose_snapshot
  read_manifest "$snapshot"
  [ "$(printf '%s' "$manifest" | json_field format)" = 1 ] ||
    die "cette sauvegarde vient d'une version plus récente de Gadia. Utilisez la commande gadia de cette version."
  postgres=$(printf '%s' "$manifest" | json_field postgres)
  image=${given:-$(printf '%s' "$manifest" | json_field image)}
  allow_image
  get_image "$image"
  image=$image_name
  # Its own files: those of another version may not suit it
  extract_program "$image" "$UPDATE_DIR" || die "l'image $image ne contient pas les fichiers de Gadia."
  [ "$postgres" -le "$(GADIA_DIR=$UPDATE_DIR/compose postgres_version)" ] ||
    die "cette sauvegarde vient de PostgreSQL $postgres, plus récent que celui de cette version de Gadia."
  [ -n "$origin" ] || [ "$(GADIA_DIR=$UPDATE_DIR/compose postgres_version)" = "$(postgres_version)" ] ||
    die "cette sauvegarde vient d'une version qui utilise un autre PostgreSQL. Restaurez-la sur un serveur neuf."
  storage=$(printf '%s' "$manifest" | json_field storage)
  domain=$(setting GADIA_DOMAIN)
  confirm_restore
  if [ "$storage" = s3 ] && [ "$origin" = new ] && [ -z "$replace" ]; then
    die "les fichiers de cet établissement sont dans S3, et un serveur d'essai pourrait les détruire. Si ce serveur remplace l'ancien, ajoutez --replace."
  fi
  [ "$(free_kb "$GADIA_DIR")" -ge $(((2 * size_mb + 1024) * 1024)) ] ||
    die "il n'y a pas assez de place sur le disque. Il faut $((2 * size_mb / 1024 + 1)) Go libres."

  say "Lecture de la sauvegarde du ${snapshot_date}…"
  fetch_backup
  # The address and the ports belong to the server, everything else to the data
  base=$GADIA_DIR/restore/gadia.env
  check_storage
  if [ -z "$origin" ]; then target=$ENV_FILE; else target=$base; fi
  domain=$(ENV_FILE=$target setting GADIA_DOMAIN)
  https=$(ENV_FILE=$target setting GADIA_HTTPS)
  http_port=${GADIA_HTTP_PORT:-$(ENV_FILE=$target setting GADIA_HTTP_PORT)}
  https_port=${GADIA_HTTPS_PORT:-$(ENV_FILE=$target setting GADIA_HTTPS_PORT)}
  local_port=${GADIA_LOCAL_PORT:-$(ENV_FILE=$target setting GADIA_LOCAL_PORT)}
  if [ -n "$origin" ]; then
    check_server
    # Nothing is in place that would have to come back
    write_files "$UPDATE_DIR"
    rm -rf "$UPDATE_DIR"
    if [ -f "$GADIA_DIR/restore/certs/cert.pem" ]; then
      cp -p "$GADIA_DIR/restore/certs/"*.pem "$GADIA_DIR/certs/"
      restart_caddy=1
    fi
    if [ -f "$GADIA_DIR/restore/compose.override.yml" ] && [ ! -f "$GADIA_DIR/compose.override.yml" ]; then
      cp "$GADIA_DIR/restore/compose.override.yml" "$GADIA_DIR/"
      override=1
    fi
    if [ "$origin" = new ] && [ "$backup_env" = "$RESTORE_ENV" ]; then adopt=$replace; fi
    set_step "$origin" || die "l'avancement n'a pas pu être écrit dans $GADIA_DIR."
    write_settings "$base" "$ENV_FILE"
  fi
  say "Téléchargement des composants manquants…"
  if [ -d "$UPDATE_DIR" ]; then
    # Named by compose.yml: older versions of Compose want it even here
    : >"$UPDATE_DIR/compose/gadia.env"
    GADIA_DIR=$UPDATE_DIR/compose pull_components
  else
    pull_components
  fi
  # Creates the volumes and the networks
  if [ "$origin" = new ]; then compose create || die "Gadia n'a pas pu être préparé."; fi

  say "Chargement des données…"
  loading=1
  load_backup
  write_settings "$base" "$ENV_FILE.restored"

  say "Mise en place…"
  # Of a former exchange: going back must not use it
  rm -rf "$GADIA_DIR/program.previous"
  if [ -d "$UPDATE_DIR" ] && [ "$https" != proxy ]; then restart_caddy=1; fi
  if ! (swap) || ! (start); then
    case "$(restore_step)" in
      swapping | starting)
        say "La restauration a échoué : retour aux données précédentes."
        roll_back
        ;;
    esac
    [ -z "$origin" ] || die "la restauration a échoué, la cause est ci-dessus. Relancez gadia restore, ou annulez-la : gadia restore --cancel"
    (start) || true
    die "la restauration a échoué, la cause est ci-dessus. Les données précédentes sont de nouveau en place."
  fi
  commit
  say "Restauration terminée : les données sont celles du $snapshot_date."
  if [ -n "$adopt" ]; then
    clean_staging
    unlock
    # Tells the former server that it is replaced
    "$BASH" "$GADIA_DIR/bin/gadia" backup || warn "la première sauvegarde de ce serveur a échoué. Une fois la cause réglée, lancez : gadia backup"
  fi
}
