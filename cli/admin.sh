# shellcheck shell=bash disable=SC2154
# Administrators, used by the "gadia" command: the first one, and those who
# lost their password or their phone. The codes only go to the terminal.

# ace <arguments...>: a command of the application
ace() { compose exec -T -w /app web node ace.js "$@"; }

# ask_ace <arguments...>: leaves what it says in $output. The colours of the
# errors are removed.
ask_ace() {
  local code=0
  output=$(NO_COLOR=1 ace "$@" 2>&1 </dev/null) || code=$?
  output=$(printf '%s\n' "$output" | sed $'s/\x1b\\[[0-9;]*m//g')
  return $code
}

ask_name() {
  while :; do
    ask "$1" ""
    [ -z "$answer" ] || break
  done
}

yes_or_no() {
  ask "$1 (oui/non)" "$2"
  case "$(lower "$answer")" in oui | o) return 0 ;; *) return 1 ;; esac
}

show_code() {
  local login code
  login=$(printf '%s\n' "$output" | sed -n 's/^.*Login: //p')
  code=$(printf '%s\n' "$output" | sed -n 's/^.*Code: //p')
  [ -n "$login" ] && [ -n "$code" ] || die "le code n'a pas pu être lu. La cause est dans : gadia logs web"
  say
  say "  Adresse     : https://$(setting GADIA_DOMAIN)/activation"
  say "  Identifiant : $login"
  say "  Code        : $code"
  say
  say "Ce code sert une fois, à choisir un mot de passe. Il ne sera plus affiché."
}

explain_ace() {
  case "$output" in
    *"No account has this login"*) die "aucun compte n'a cet identifiant." ;;
    *"This account is disabled"*) die "ce compte est désactivé. Un administrateur peut le réactiver dans Gadia." ;;
    *"Validation failure"* | *"VALIDATION"*) die "ce nom n'est pas valide." ;;
    *) die "la commande a échoué : $(printf '%s\n' "$output" | grep . | head -1 | cut -c1-300)" ;;
  esac
}

need_web() {
  [ "$(state web)" = "en marche" ] || die "Gadia doit être en marche. Lancez : gadia start"
}

# has_admin: whether somebody can manage this school, even if they have not
# used their code yet
has_admin() {
  ask_ace admin:list || explain_ace
  printf '%s\n' "$output" | grep -qE ' (active|pending)$'
}

create_admin() {
  local first last more=()
  if has_admin; then
    say "Gadia a déjà un administrateur :"
    printf '%s\n' "$output" | awk 'NF == 2 { print "  " $1 }'
    say "S'il a perdu son mot de passe : gadia admin --code <identifiant>"
    yes_or_no "En créer un autre ?" non || return 0
    more=(--even-if-one)
  fi
  ask_name "Prénom"
  first=$answer
  ask_name "Nom"
  last=$answer
  ask_ace admin:create "--first-name=$first" "--last-name=$last" "${more[@]+"${more[@]}"}" || explain_ace
  show_code
}

manage_admins() {
  local option='' login='' output=''
  case "${1:-}" in
    '') ;;
    --code | --remove-second-step)
      [ $# -ge 2 ] || misuse "il manque un identifiant après $1"
      [ $# -eq 2 ] || misuse "option inconnue : $3"
      option=$1 login=$2
      [[ $login =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || die "cet identifiant n'est pas valide."
      ;;
    *) misuse "option inconnue : $1" ;;
  esac
  need_web
  case "$option" in
    '') create_admin ;;
    --code)
      ask_ace account:code "$login" || explain_ace
      show_code
      ;;
    --remove-second-step)
      ask_ace account:mfa:remove "$login" || explain_ace
      say "La double authentification de $login est retirée : son mot de passe suffit pour se connecter."
      ;;
  esac
}

# After an installation. A failure here leaves Gadia running.
offer_admin() {
  local output=''
  ! (has_admin) >/dev/null 2>&1 || return 0
  if [ -z "$yes" ] && yes_or_no "Créer maintenant le premier administrateur ?" oui; then
    (manage_admins) || warn "Gadia fonctionne, mais n'a pas d'administrateur. Pour recommencer : gadia admin"
  else
    say "Pour créer le premier administrateur : gadia admin"
  fi
}

report_admins() {
  local output='' active
  if [ "$(state web)" != "en marche" ] || ! ask_ace admin:list; then
    report Attention Administrateur "non vérifié, car web ne répond pas"
    return 0
  fi
  active=$(printf '%s\n' "$output" | grep -cE ' active$') || true
  if [ "$active" -ge 2 ]; then
    report OK Administrateur "$active comptes actifs"
  elif [ "$active" = 1 ]; then
    report Attention Administrateur "il n'y en a qu'un" "Nommez-en un autre dans Gadia, au cas où il s'absente."
  elif printf '%s\n' "$output" | grep -qE ' pending$'; then
    report Attention Administrateur "il n'a pas encore choisi son mot de passe" "Pour un autre code : gadia admin --code <identifiant>"
  else
    report Problème Administrateur "il n'y en a aucun" "Lancez : gadia admin"
  fi
}
