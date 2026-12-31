# shellcheck shell=bash disable=SC2154
# Ways into Gadia, used by the "gadia" command: the state of the ENT of the
# school, and a way back in when it fails. The settings stay in Gadia.

SPACES='pupil:élèves guardian:parents teacher:professeurs supervisor:surveillants school_life:vie-scolaire management:direction admin:administrateur'

# space_name <role>
space_name() {
  local pair
  for pair in $SPACES; do
    if [ "${pair%%:*}" = "$1" ]; then printf '%s' "${pair#*:}"; fi
  done
}

# space_role <name>: nothing when there is no such space. The accent is optional.
space_role() {
  local pair wanted=$1
  [ "$wanted" != eleves ] || wanted=élèves
  for pair in $SPACES; do
    if [ "${pair#*:}" = "$wanted" ]; then printf '%s' "${pair%%:*}"; fi
  done
}

# left_to_ent: roles whose space only opens with an ENT, from $output
left_to_ent() { awk '$1 == "space" && $3 == "-" && $4 > 0 { print $2 }' <<<"$output"; }

outcome_text() {
  case "$1" in
    found) say "il répond et accepte l'identifiant et le secret" ;;
    unreachable) say "il ne répond pas" ;;
    secret) say "son secret ne peut plus être lu" ;;
    unchecked) say "activé, non essayé" ;;
    *) say "sa réponse n'est pas la bonne : l'identifiant ou le secret a peut-être changé" ;;
  esac
}

show_sign_in() {
  local kind first second third any=''
  ask_ace sign_in:show ${1:+"$1"} || explain_ace
  while read -r kind first second third; do
    [ "$kind" = provider ] || continue
    any=1
    if [ "$first" = on ]; then
      say "ENT « $third » : $(outcome_text "$second")"
    else
      say "ENT « $third » : désactivé"
    fi
  done <<<"$output"
  [ -n "$any" ] || say "Aucun ENT n'est réglé. Chacun entre avec son compte Gadia."
  say
  say "Espaces :"
  while read -r kind first second third; do
    [ "$kind" = space ] || continue
    case "$second $third" in
      "gadia 0") second="compte Gadia" ;;
      "gadia "*) second="compte Gadia et ENT" ;;
      "- 0") second="fermé" ;;
      *) second="ENT seulement" ;;
    esac
    say "  $(space_name "$first") : $second"
  done <<<"$output"
}

open_spaces() {
  local roles kind role count
  if [ "$1" = tous ]; then
    ask_ace sign_in:show || explain_ace
    roles=$(left_to_ent)
    if [ -z "$roles" ]; then
      say "Aucun espace ne dépend seulement de l'ENT. Rien n'a changé."
      return 0
    fi
  else
    roles=$(space_role "$1")
    [ -n "$roles" ] || die "cet espace n'existe pas. Choisissez : tous, eleves, parents, professeurs, surveillants, vie-scolaire ou direction."
  fi
  # shellcheck disable=SC2086 # one argument for each role
  ask_ace sign_in:open $roles || explain_ace
  while read -r kind role count; do
    [ "$kind" = opened ] || continue
    say "L'espace $(space_name "$role") s'ouvre de nouveau avec un compte Gadia."
    [ "$count" = 0 ] || say "  Sans mot de passe : $count. Il leur faut un code imprimé, dans « Personnes »."
  done <<<"$output"
  say
  say "L'ENT reste réglé. Pour revenir en arrière : Réglages, puis Connexion, dans Gadia."
}

manage_sign_in() {
  local output=''
  case "${1:-}" in
    '') [ $# -eq 0 ] || misuse "option inconnue" ;;
    --test) [ $# -eq 1 ] || misuse "option inconnue : $2" ;;
    --open)
      [ $# -ge 2 ] || misuse "il manque un espace après --open"
      [ $# -eq 2 ] || misuse "option inconnue : $3"
      ;;
    *) misuse "option inconnue : $1" ;;
  esac
  need_web
  case "${1:-}" in
    '') show_sign_in ;;
    --test) show_sign_in --check ;;
    --open) open_spaces "$2" ;;
  esac
}

report_sign_in() {
  local output='' kind state outcome name any='' alone mark fix
  if [ "$(state web)" != "en marche" ] || ! ask_ace sign_in:show --check; then
    report Attention ENT "non vérifié, car web ne répond pas"
    return 0
  fi
  alone=$(left_to_ent)
  while read -r kind state outcome name; do
    [ "$kind $state" = "provider on" ] || continue
    any=1
    if [ "$outcome" = found ]; then
      report OK ENT "« $name » répond"
      continue
    fi
    # Other people still come in with their Gadia account
    mark=Attention fix="Vérifiez-le dans Gadia : Réglages, puis Connexion."
    if [ -n "$alone" ]; then
      mark=Problème fix="Des personnes n'ont pas d'autre moyen d'entrer. Pour leur ouvrir le compte Gadia : gadia sign-in --open tous"
    fi
    report "$mark" ENT "« $name » : $(outcome_text "$outcome")" "$fix"
  done <<<"$output"
  [ -n "$any" ] || report OK ENT "non réglé, chacun entre avec son compte Gadia"
}
