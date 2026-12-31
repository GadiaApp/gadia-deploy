#!/usr/bin/env bash
# Sets the key of Météo-France, with a stand-in inside the application.
# Usage: tests/weather.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_LOCAL_PORT=15633
key='eyJ4NXQiOiJ0ZXN0In0=.eyJzdWIiOiJ0ZXN0In0=.a-key_of+the/tests=='

gadia() { "$root/cli/gadia" "$@" >"$work/out" 2>&1; }
answers() { printf '%s\n' "$@"; }
settings() { grep -E '^METEO_FRANCE_' "$env" || true; }
says() { grep -q -- "$1" "$work/out" || fail "the reason should be given: $1"; }
doctor_says() {
  gadia doctor || true
  grep -q -- "$1" "$work/out" || fail "doctor should say: $1"
}

gadia install --yes --image "$image" --domain "$domain" --https proxy || fail "the installation should succeed"
doctor_says "OK *Météo.*non réglée"
refused "n'est pas réglée" weather --test

mkdir "$work/weather"
printf '%s' "$key" >"$work/weather/key"
echo up >"$work/weather/state"
cp "$root/tests/meteo-france.mjs" "$work/weather/"
chmod -R a+rX "$work/weather"
cat >"$GADIA_DIR/compose.override.yml" <<END
x-weather: &weather
  environment: { NODE_OPTIONS: "--import /weather/meteo-france.mjs" }
  volumes: ["$work/weather:/weather:ro"]
services: { web: *weather, worker: *weather }
END
gadia start || fail "start"
cp "$env" "$work/before"
unchanged() { cmp -s "$env" "$work/before" || fail "the settings should not change"; }

echo "1. A key that does not work is not saved"
wrong=a-key-that-is-long-enough-but-wrong
if answers "$wrong" | gadia weather; then fail "a wrong key should be refused"; fi
says "refuse la clé"
if grep -q "$wrong" "$work/out"; then fail "the key should not be shown"; fi
unchanged

echo "2. A key that works is saved"
answers short "sudo gadia weather | cat; it is not a key at all" "  $key  " | gadia weather || fail "the key should be accepted"
if grep -qF -- "$key" "$work/out"; then fail "the key should not be shown"; fi
[ "$(settings)" = "METEO_FRANCE_KEY=$key" ] || fail "the key should be written as it is"
for service in web worker; do
  [ "$(docker exec "$GADIA_PROJECT-$service-1" printenv METEO_FRANCE_KEY)" = "$key" ] || fail "$service should receive the key"
done
[ "$(mode "$env")" = 600 ] || fail "the settings should stay private"
gadia weather --test || fail "the test should succeed"
doctor_says "OK *Météo.*accepte la clé"

echo "3. The key can be kept"
answers "" | gadia weather || fail "the current key should be kept"
[ "$(settings | wc -l)" -eq 1 ] || fail "the key should be written once"

echo "4. A breakdown is reported"
echo down >"$work/weather/state"
doctor_says "Attention *Météo.*ne répond pas"
refused "ne répond pas" weather --test

echo "5. The weather can be left"
gadia weather --off || fail "the weather should be left"
diff <(sort "$work/before") <(sort "$env") || fail "the other settings should remain"
refused "option inconnue" weather --unknown

echo "OK"
