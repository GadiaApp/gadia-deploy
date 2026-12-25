# shellcheck shell=bash disable=SC2154
# Mail server of the school, used by the "gadia" command. The settings are
# tried before they are written. The password goes through the standard input:
# never in the arguments, which other users of the server could read.

MAIL_NAMES='SMTP_HOST|SMTP_PORT|SMTP_SECURITY|SMTP_USER|SMTP_PASSWORD|MAIL_FROM'

# try_mail <settings> [address]: leaves the answer in $output
try_mail() {
  local code=0 options=()
  [ -z "${2:-}" ] || options=("--to=$2")
  output=$(
    # shellcheck disable=SC2016
    printf '%s\n' "$1" | compose exec -T -w /app web sh -c '
      while IFS= read -r line; do [ -z "$line" ] || export "$line"; done
      export NO_COLOR=1
      exec node ace.js mail:check "$@"
    ' sh "${options[@]+"${options[@]}"}" 2>&1
  ) || code=$?
  output=$(printf '%s\n' "$output" | sed $'s/\x1b\\[[0-9;]*m//g')
  return $code
}

# Why the last try failed
mail_problem() {
  case "$output" in
    *connection:*) say "le serveur ne répond pas. Vérifiez son adresse, le port et le pare-feu" ;;
    *certificate:*) say "le certificat du serveur n'est pas valable pour cette adresse" ;;
    *encryption:*) say "le serveur n'accepte pas ce chiffrement. Essayez l'autre, avec son port" ;;
    *credentials:*) say "l'identifiant ou le mot de passe est refusé" ;;
    *recipient:*) say "le serveur refuse l'expéditeur ou le destinataire" ;;
    *) say "le serveur refuse l'envoi : $(printf '%s\n' "$output" | grep . | head -1 | cut -c1-300)" ;;
  esac
}

is_address() { [[ $1 =~ ^[^[:space:]@\<\>,\;\"]+@[^[:space:]@\<\>,\;\"]+$ ]]; }

ask_address() {
  while :; do
    ask "$1" "$2"
    if is_address "$answer"; then break; fi
    say "Cette adresse n'est pas valide."
  done
}

ask_server() {
  while :; do
    ask "Serveur d'envoi, par exemple smtp.mon-lycee.fr" "$host"
    if [[ $answer =~ ^[A-Za-z0-9.:-]+$ ]]; then break; fi
    say "Écrivez seulement son nom, sans port."
  done
  host=$answer
}

ask_security() {
  local current=1 usual
  case "$security" in tls) current=2 ;; none) current=3 ;; esac
  say "Chiffrement :"
  say "  1. STARTTLS, le plus courant (port 587)"
  say "  2. TLS dès la connexion (port 465)"
  say "  3. Aucun, seulement pour un relais du réseau de l'établissement (port 25)"
  while :; do
    ask "Votre choix" "$current"
    case "$answer" in
      1) security=starttls usual=587 ;;
      2) security=tls usual=465 ;;
      3) security=none usual=25 ;;
      *) continue ;;
    esac
    break
  done
  [ "$answer" = "$current" ] || port=
  while :; do
    ask "Port" "${port:-$usual}"
    if [[ $answer =~ ^[1-9][0-9]{0,4}$ ]] && [ "$answer" -le 65535 ]; then break; fi
  done
  port=$answer
}

ask_account() {
  local former=$user
  if [ "$security" = none ]; then
    user='' password=''
    return 0
  fi
  ask "Identifiant, ou - si le serveur n'en demande pas" "$user"
  user=$answer
  if [ -z "$user" ] || [ "$user" = - ]; then
    user='' password=''
    return 0
  fi
  if [ -n "$password" ] && [ "$user" = "$former" ]; then
    ask_secret "Mot de passe (il ne s'affiche pas), ou Entrée pour garder l'actuel"
    password=${answer:-$password}
    return 0
  fi
  ask_secret "Mot de passe (il ne s'affiche pas)"
  password=$answer
  [ -n "$password" ] || die "un identifiant sans mot de passe ne suffit pas. Rien n'a changé."
}

# save_mail <settings>: in one go, and never readable by others
save_mail() {
  (
    umask 077
    new=$ENV_FILE.new
    trap 'rm -f "$new"' EXIT
    { awk 1 "$ENV_FILE" | grep -Ev "^($MAIL_NAMES)=" && printf '%s' "$1"; } >"$new" &&
      flush "$new" && mv "$new" "$ENV_FILE"
  ) || die "les réglages n'ont pas pu être écrits dans $ENV_FILE."
  compose up -d --wait --wait-timeout "$TIMEOUT" --no-deps worker web || not_started
}

choose_mail() {
  local host port security user password from settings to
  host=$(setting SMTP_HOST) port=$(setting SMTP_PORT) security=$(setting SMTP_SECURITY)
  user=$(setting SMTP_USER) password=$(setting SMTP_PASSWORD) from=$(setting MAIL_FROM)
  ask_server
  ask_security
  ask_account
  ask_address "Adresse de l'expéditeur, par exemple gadia@mon-lycee.fr" "$from"
  from=$answer
  ask_address "Votre adresse, pour recevoir un message d'essai" ""
  to=$answer
  settings="SMTP_HOST=$host
SMTP_PORT=$port
SMTP_SECURITY=$security
SMTP_USER=$user
SMTP_PASSWORD=$password
MAIL_FROM=$from
"
  say "Essai en cours…"
  try_mail "$settings" "$to" || die "$(mail_problem). Rien n'a été enregistré."
  lock
  save_mail "$settings"
  say "Les e-mails sont réglés. Un message est parti à $to : vérifiez qu'il est arrivé, et pas dans les indésirables."
}

set_mail() {
  local output=''
  case "${1:-}" in
    '') [ $# -eq 0 ] || misuse "option inconnue" ;;
    --test)
      [ $# -ge 2 ] || misuse "il manque une adresse après --test"
      [ $# -eq 2 ] || misuse "option inconnue : $3"
      is_address "$2" || die "cette adresse n'est pas valide."
      ;;
    --off) [ $# -eq 1 ] || misuse "option inconnue : $2" ;;
    *) misuse "option inconnue : $1" ;;
  esac
  check_restored
  [ -w "$ENV_FILE" ] || die "$ENV_FILE n'est pas modifiable. Relancez la commande avec sudo."
  need_web
  case "${1:-}" in
    '') choose_mail ;;
    --test)
      [ -n "$(setting SMTP_HOST)" ] || die "les e-mails ne sont pas réglés. Lancez : gadia mail"
      try_mail "" "$2" || die "$(mail_problem)."
      say "Un message est parti à $2 : vérifiez qu'il est arrivé, et pas dans les indésirables."
      ;;
    --off)
      lock
      save_mail ""
      say "Gadia n'envoie plus d'e-mails. Les codes sur papier font le travail."
      ;;
  esac
}

report_mail() {
  local output='' host
  host=$(setting SMTP_HOST)
  if [ -z "$host" ]; then
    report OK E-mail "non réglé, les codes sont donnés sur papier"
  elif [ "$(state web)" != "en marche" ]; then
    report Attention E-mail "non vérifié, car web ne fonctionne pas"
  elif try_mail ""; then
    report OK E-mail "$host accepte la connexion"
  else
    report Problème E-mail "$(mail_problem)" "Pour changer les réglages : gadia mail"
  fi
}
