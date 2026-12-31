# shellcheck shell=bash disable=SC2154
# Weather of the displays, given by Météo-France, used by the "gadia" command.
# Each server has its own key: a school can do without it.

WEATHER_NAMES='METEO_FRANCE_KEY'

# Why the last try failed
weather_problem() {
  case "$output" in
    *key:*) say "Météo-France refuse la clé. Vérifiez qu'elle est copiée en entier, qu'elle n'a pas expiré, et que votre compte est abonné à l'API « Modèle AROME »" ;;
    *busy:*) say "cette clé a trop de demandes. Réessayez dans quelques minutes" ;;
    *connection:*) say "Météo-France ne répond pas comme prévu. Vérifiez que la clé est copiée en entier et que ce serveur peut sortir en HTTPS, puis réessayez" ;;
    *) say "la météo ne peut pas être essayée : $(printf '%s\n' "$output" | grep . | head -1 | cut -c1-300)" ;;
  esac
}

ask_weather() {
  while :; do
    if [ -n "$key" ]; then
      ask_secret "Clé Météo-France (elle ne s'affiche pas), ou Entrée pour garder l'actuelle"
      answer=${answer:-$key}
    else
      ask_secret "Clé Météo-France (elle ne s'affiche pas)"
    fi
    # A key that is pasted often brings spaces with it
    answer=${answer//[[:space:]]/}
    if [[ $answer =~ ^[A-Za-z0-9._=+/-]+$ ]] && [ ${#answer} -ge 30 ] && [ ${#answer} -le 5000 ]; then break; fi
    say "Ce n'est pas une clé Météo-France : c'est une longue suite de lettres et de chiffres."
  done
  key=$answer
}

choose_weather() {
  local key settings
  key=$(setting METEO_FRANCE_KEY)
  if [ -z "$key" ]; then
    say "La clé est gratuite, sur https://portail-api.meteofrance.fr : créez un compte,"
    say "abonnez-vous à l'API « Modèle AROME », puis générez une clé."
  fi
  ask_weather
  settings="METEO_FRANCE_KEY=$key
"
  say "Essai en cours…"
  try_settings "$settings" weather:check || die "$(weather_problem). Rien n'a été enregistré."
  lock
  save_settings "$WEATHER_NAMES" "$settings"
  say "La météo est réglée. Dans Gadia, choisissez la commune : « Réglages », puis « Météo des écrans »."
}

set_weather() {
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
    '') choose_weather ;;
    --test)
      [ -n "$(setting METEO_FRANCE_KEY)" ] || die "la météo n'est pas réglée. Lancez : gadia weather"
      try_settings "" weather:check || die "$(weather_problem)."
      say "Météo-France répond et accepte la clé."
      ;;
    --off)
      lock
      save_settings "$WEATHER_NAMES" ""
      say "Gadia n'appelle plus Météo-France. Les écrans ne montrent plus la météo."
      ;;
  esac
}

report_weather() {
  local output=''
  if [ -z "$(setting METEO_FRANCE_KEY)" ]; then
    report OK Météo "non réglée, les écrans ne la montrent pas"
  elif [ "$(state web)" != "en marche" ]; then
    report Attention Météo "non vérifiée, car web ne fonctionne pas"
  elif try_settings "" weather:check; then
    report OK Météo "Météo-France répond et accepte la clé"
  else
    # The displays do without it: the rest of Gadia works
    report Attention Météo "$(weather_problem)" "Pour changer la clé : gadia weather"
  fi
}
