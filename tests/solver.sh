#!/usr/bin/env bash
# Sets the solver of the school, with a stand-in that speaks HTTPS.
# Usage: tests/solver.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_LOCAL_PORT=15533
# shellcheck disable=SC2016 # kept as it is
key='gds_$KEY-"of"-the-tests'

gadia() { "$root/cli/gadia" "$@" >"$work/out" 2>&1; }
answers() { printf '%s\n' "$@"; }
settings() { grep -E '^SOLVER_' "$env" || true; }
doctor_says() {
  gadia doctor || true
  grep -q -- "$1" "$work/out" || fail "doctor should say: $1"
}
says() { grep -q -- "$1" "$work/out" || fail "the reason should be given: $1"; }

gadia install --yes --image "$image" --domain "$domain" --https proxy || fail "the installation should succeed"
doctor_says "OK *Solveur.*non réglé"
refused "n'est pas réglé" solver --test

mkdir "$work/solver"
printf '%s' "$key" >"$work/solver/key"
cp "$root/tests/solver.mjs" "$work/solver/"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=solver" -addext "subjectAltName=DNS:solver" \
  -keyout "$work/solver/key.pem" -out "$work/solver/cert.pem" 2>/dev/null
chmod -R a+rX "$work/solver"
docker run -d --name "$GADIA_PROJECT-solver" --network "${GADIA_PROJECT}_front" --network-alias solver -u 0 \
  -v "$work/solver:/solver:ro" --entrypoint node "$image" /solver/solver.mjs >/dev/null
cp "$env" "$work/before"
unchanged() { cmp -s "$env" "$work/before" || fail "the settings should not change"; }

echo "1. Settings that do not work are not saved"
if answers https://solver:8443 "$key" | gadia solver; then fail "an unknown certificate should be refused"; fi
says "ne répond pas"
unchanged
cat >"$GADIA_DIR/compose.override.yml" <<END
x-trust: &trust
  environment: { NODE_EXTRA_CA_CERTS: /solver/cert.pem }
  volumes: ["$work/solver/cert.pem:/solver/cert.pem:ro"]
services: { web: *trust, worker: *trust }
END
gadia start || fail "start"
if answers https://solver:8443 "a-key-that-is-wrong" | gadia solver; then fail "a wrong key should be refused"; fi
says "clé est refusée"
if grep -q "a-key-that-is-wrong" "$work/out"; then fail "the key should not be shown"; fi
unchanged
if answers https://absent.invalid "$key" | gadia solver; then fail "an unknown address should be refused"; fi
says "ne répond pas"
unchanged

echo "2. Settings that work are saved"
answers http://solver:8443 https://solver:8443/v1 https://solver:8443/ short "$key" | gadia solver ||
  fail "the settings should be accepted"
if grep -qF -- "$key" "$work/out"; then fail "the key should not be shown"; fi
[ "$(settings | sort)" = "SOLVER_KEY=$key
SOLVER_URL=https://solver:8443" ] || fail "the settings should be written as they are"
for service in web worker; do
  [ "$(docker exec "$GADIA_PROJECT-$service-1" printenv SOLVER_KEY)" = "$key" ] ||
    fail "$service should receive the key as it is"
done
[ "$(mode "$env")" = 600 ] || fail "the settings should stay private"
doctor_says "OK *Solveur.*https://solver:8443"
gadia solver --test || fail "the test should succeed"

echo "3. The key can be kept, but never sent to another address"
answers "" "" | gadia solver || fail "the current settings should be kept"
[ "$(settings | wc -l)" -eq 2 ] || fail "each setting should be written once"
if answers https://other.invalid "" | gadia solver; then fail "another address should need its key"; fi
[ "$(settings | wc -l)" -eq 2 ] || fail "the settings should stay"

echo "4. The problems are reported"
docker kill -s USR1 "$GADIA_PROJECT-solver" >/dev/null
doctor_says "Problème *Solveur.*versions compatibles"
docker stop -t 0 "$GADIA_PROJECT-solver" >/dev/null
doctor_says "Problème *Solveur.*ne répond pas"
refused "ne répond pas" solver --test

echo "5. The solver can be left"
gadia solver --off || fail "the solver should be left"
diff <(sort "$work/before") <(sort "$env") || fail "the other settings should remain"
refused "option inconnue" solver --unknown

echo "OK"
