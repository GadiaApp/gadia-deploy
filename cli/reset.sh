# shellcheck shell=bash disable=SC2034,SC2154
# Starts again without any data, used by the "gadia" command. The exchange, the
# way back and the state on the disk are those of restore.sh. Here, the data
# that comes in is an empty database, which the migrations then fill.

confirm_# Without the standard input: it holds the next answers of the person
erase() {
  if [ -n "$skip_backup" ]; then
    warn "les données sont effacées sans nouvelle sauvegarde."
  else
    unlock
    "$BASH" "$GADIA_DIR/bin/gadia" backup || die "la sauvegarde a échoué, rien n'a été effacé. Pour effacer quand même : --skip-backup"
    lock
    check_restored
  fi

  say "Réinitialisation…"
  kind=reset origin='' adopt='' override=''
  on_exit abandon_reset
  rm -rf "$GADIA_DIR/program.previous" "$UPDATE_DIR"
  prepare_empty || die "la base vide n'a pas pu être préparée. Rien n'a été effacé."
  if ! (swap) || ! (start); then
    case "$(restore_step)" in
      swapping | starting)
        say "La réinitialisation a échoué : retour aux données précédentes."
        roll_back
        ;;
    esac
    (start) || true
    die "la réinitialisation a échoué, la cause est ci-dessus. Les données précédentes sont de nouveau en place."
  fi
  commit
}

reset() {
  local answer
  warn "tout ce que contient Gadia ($domain) sera effacé, comme après une nouvelle installation : années, élèves, personnel, emplois du temps, absences, fichiers, écrans, réglages de l'établissement et tous les comptes, même ceux des administrateurs."
  say "Les réglages de ce serveur restent : adresse, certificat, e-mails, solveur et sauvegardes."
  if [ "$storage" = s3 ]; then
    warn "les fichiers de l'établissement sont dans S3 : Gadia ne les utilisera plus, mais c'est à vous de les y effacer."
  fi
  [ -z "$yes" ] || return 0
  ask "Pour tout effacer, tapez $domain" ""
  [ "$(lower "$answer")" = "$domain" ] || die "réinitialisation annulée, rien n'a changé."
}

# Nothing in place changes here: Gadia still works with its data
prepare_empty() {
  forget_restored
  admin -c 'create database gadia_restored' || return 1
  if [ "$storage" != s3 ]; then
    in_volume 'mkdir -p files.restored; chown 1000:1000 files.restored; chmod 755 files.restored' || return 1
  fi
  cp -p "$ENV_FILE" "$ENV_FILE.restored"
}

# Before the exchange, a failure only leaves an empty copy to remove
abandon_reset() {
  [ -n "$(restore_step)" ] || forget_restored
}

reset() {
  local yes='' skip_backup='' restart_caddy='' storage domain
  while [ $# -gt 0 ]; do
    case "$1" in
      --yes) yes=1 ;;
      --skip-backup) skip_backup=1 ;;
      *) misuse "option inconnue : $1" ;;
    esac
    shift
  done
  [ -w "$GADIA_DIR" ] || die "$GADIA_DIR n'est pas modifiable. Relancez la commande avec sudo."
  lock
  check_restored
  storage=$(setting STORAGE_DISK) domain=$(setting GADIA_DOMAIN)
  if [ -z "$skip_backup" ] && [ ! -f "$BACKUP_FILE" ]; then
    die "Gadia n'est pas sauvegardé, et rien ne pourrait revenir. Pour choisir où : gadia backup --to <destination>. Pour effacer quand même : --skip-backup"
  fi
  if has_database gadia_previous </dev/null || ! in_volume '[ ! -e files.previous ]'; then
    die "des données d'une ancienne opération existent encore (base gadia_previous, dossier files.previous). Vérifiez-les, puis supprimez-les."
  fi
  confirm_reset

  erase </dev/null
  say "Réinitialisation terminée : Gadia est vide."
  if [ -f "$BACKUP_FILE" ]; then
    say "Les anciennes données sont encore dans les sauvegardes. Pour les reprendre : gadia restore"
  fi
  offer_admin
}
