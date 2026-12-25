#!/usr/bin/env bash
# From an empty server to an administrator who is signed in.
# Usage: tests/admin.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_LOCAL_PORT=15333

gadia() { "$root/cli/gadia" "$@" >"$work/out" 2>&1; }
doctor_says() {
  gadia doctor || true
  grep -q -- "$1" "$work/out" || fail "doctor should say: $1"
}

echo "1. The installation offers to name an administrator"
printf '%s\n' "$domain" 3 "" oui "Marie-Hélène" "D'Arcy Le Goff" | gadia install --image "$image" ||
  fail "the installation should succeed"
login=$(shown Identifiant) code=$(shown Code)
[ -n "$login" ] && [ -n "$code" ] || fail "a login and a code should be shown"
grep -q "https://$domain/activation" "$work/out" || fail "the address should be shown"
doctor_says "Attention *Administrateur.*pas encore choisi"

echo "2. The code opens the account, once"
open_session "$login" "$code" || fail "the code should be accepted"
[ "$(session_status)" = 200 ] || fail "the session should be open"
grep -q '"step":"setup"' "$work/session" || fail "an administrator should need a second step"
if open_session "$login" "$code"; then fail "the code should not be accepted twice"; fi
doctor_says "Attention *Administrateur.*qu'un"

echo "3. Another one needs an explicit answer"
printf '\n' | gadia admin || fail "the command should stop without any error"
grep -q "$login" "$work/out" || fail "the present administrator should be named"
[ "$(sql "select count(*) from accounts")" = 1 ] || fail "nobody should be added"
printf '%s\n' oui Paul Martin | gadia admin || fail "another administrator should be added"
second=$(shown Identifiant)
[ "$second" = paul.martin ] || fail "the login should be made from the name"
open_session "$second" "$(shown Code)" || fail "the code should be accepted"
doctor_says "OK *Administrateur.*2"

echo "4. A lost password and a lost phone"
gadia admin --code "$second" || fail "a new code should be given"
code=$(shown Code)
open_session "$second" "$code" || fail "the new code should be accepted"
sql "insert into mfa_methods (id, account_id, kind, secret, confirmed_at, created_at, updated_at) select gen_random_uuid(), id, 'totp', 'x', now(), now(), now() from accounts where login = '$second'" ||
  fail "a second step should be added"
gadia admin --remove-second-step "$second" || fail "the second step should be removed"
[ "$(sql 'select count(*) from mfa_methods')" = 0 ] || fail "no second step should be left"
refused "aucun compte" admin --code nobody.here
refused "pas valide" admin --code "--help"
refused "manque" admin --code
refused "option inconnue" admin --unknown

echo "5. No code reaches the logs"
gadia logs || fail "logs"
for value in "$code" "$login"; do
  if grep -qF -- "$value" "$work/out"; then fail "the logs should not contain a login or a code"; fi
done

echo "6. Nothing works without Gadia"
docker stop "$GADIA_PROJECT-web-1" >/dev/null
refused "gadia start" admin

echo "OK"
