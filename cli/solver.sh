# shellcheck shell=bash disable=SC2154
# Automatic timetable of the school, used by the "gadia" command. The solver
# is another service, on another address: a school can do without it.

SOLVER_NAMES='SOLVER_URL|SOLVER_KEY'

# Why the last try failed
solver_problem() {
  case "$output" in
    *key:*) say "la clé est refusée. Demandez-en une autre à celui qui gère le solveur" ;;
    *version:*) say "le solveur et Gadia n'ont pas des versions compatibles. Mettez les deux à jour" ;;
    *busy:*) say "le solveur a trop de demandes. Réessayez dans quelques minutes" ;;
    *connection:*) say "le solveur ne répond pas. Vérifiez son adresse, son certificat et le pare-feu" ;;
    *) say "le solveur ne peut pas être essayé : $(printf '%s\n' "$output" | grep . | head -1 | cut -c1-300)" ;;
  esac
}

ask_solver() {
  while :; do
    ask "Adresse du solveur, par exemple https://solveur.exemple.fr" "$url"
    answer=${answer%/}
    if [[ $answer =~ ^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?$ ]]; then break; fi
    say "Écrivez une adresse qui commence par https://, sans rien après le nom."
  done
  # A key is never sent to another address than its own
  [ "$answer" = "$url" ] || key=''
  url=$answer
  while :; do
    if [ -n "$key" ]; then
      ask_secret "Clé (elle ne s'affiche pas), ou Entrée pour garder l'actuelle"
      answer=${answer:-$key}
    else
      ask_secret "Clé (elle ne s'affiche pas)"
    fi
    if [[ $answer =~ ^[[:graph:]]+$ ]] && [ ${#answer} -ge 16 ] && [ ${#answer} -le 500 ]; then break; fi
    say "Ce n'est pas une clé du solveur : elle a au moins 16 caractères, sans espace."
  done
  key=$answer
}

choose_solver() {
  local url key settings
  url=$(setting SOLVER_URL) key=$(setting SOLVER_KEY)
  ask_solver
  settings="SOLVER_URL=$url
SOLVER_KEY=$key
"
  say "Essai en cours…"
  try_settings "$settings" solver:check || die "$(solver_problem). Rien n'a été enregistré."
  lock
  save_settings "$SOLVER_NAMES" "$settings"
  say "Le solveur est réglé. Dans Gadia, « Construire » propose maintenant le calcul automatique."
}

set_solver() {
  local output=''
  case "${1:-}" in
    '') [ $# -eq 0 ] || misuse "option inconnue" ;;
    --test | --off) [ $# -eq 1 ] || misuse "option inconnue : $2" ;;
    *) misuse "option inconnue : $1" ;;
  esac
  check_restored
  [ -w "$ENV_FILE" ] || die "$ENV_FILE n'est pas modifiable. Relancez la commande avec sudo."
  need_web
  case "${1:-}" in
    '') choose_solver ;;
    --test)
      [ -n "$(setting SOLVER_URL)" ] || die "le solveur n'est pas réglé. Lancez : gadia solver"
      try_settings "" solver:check || die "$(solver_problem)."
      say "Le solveur répond et accepte la clé."
      ;;
    --off)
      lock
      save_settings "$SOLVER_NAMES" ""
      say "Gadia n'utilise plus le solveur. L'emploi du temps se construit à la main."
      ;;
  esac
}

report_solver() {
  local output='' url
  url=$(setting SOLVER_URL)
  if [ -z "$url" ]; then
    report OK Solveur "non réglé, l'emploi du temps se construit à la main"
  elif [ "$(state web)" != "en marche" ]; then
    report Attention Solveur "non vérifié, car web ne fonctionne pas"
  elif try_settings "" solver:check; then
    report OK Solveur "$url répond et accepte la clé"
  else
    report Problème Solveur "$(solver_problem)" "Pour changer les réglages : gadia solver"
  fi
}
