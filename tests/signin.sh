#!/usr/bin/env bash
# Shows how people come into Gadia, and opens a space again when its ENT fails.
# The API tests go through a real ENT: here, its secret cannot be read.
# Usage: tests/signin.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_LOCAL_PORT=15733

gadia() { "$root/cli/gadia" "$@" >"$work/out" 2>&1; }
says() { grep -q -- "$1" "$work/out" || fail "the command should say: $1"; }
doctor_says() {
  gadia doctor || true
  says "$1"
}
is_open() { sql "select coalesce((select is_gadia_allowed from space_settings where role = '$1'), true)"; }

gadia install --yes --image "$image" --domain "$domain" --https proxy || fail "the installation should succeed"

echo "1. Without any ENT"
gadia sign-in || fail "the state should be shown"
says "Aucun ENT"
says "parents : compte Gadia"
doctor_says "OK *ENT.*non réglé"
gadia sign-in --open tous || fail "there is nothing to open"
says "Rien n'a changé"

echo "2. An ENT that fails"
sql "insert into identity_providers (id, name, issuer, client_id, client_secret, secret_saved_at, is_active, created_at, updated_at)
  values ('6f1c7a52-8d0e-4c39-9a57-2f3f0d9e1b11', 'Mon ENT', 'https://ent.example.org', 'gadia', 'unreadable', now(), true, now(), now())" ||
  fail "an ENT should be added"
doctor_says "Attention *ENT.*Mon ENT.*secret"
sql "insert into space_settings (role, is_gadia_allowed) values ('guardian', false), ('pupil', false);
  insert into space_providers (role, provider_id) values ('guardian', '6f1c7a52-8d0e-4c39-9a57-2f3f0d9e1b11')" ||
  fail "a space should be left to the ENT"
doctor_says "Problème *ENT.*Mon ENT"
says "gadia sign-in --open tous"
gadia sign-in --test || fail "the state should be shown"
says "parents : ENT seulement"
says "élèves : fermé"
if grep -qE "ent.example.org|unreadable" "$work/out"; then fail "neither the address nor the secret should be shown"; fi

echo "3. The way back in"
gadia sign-in --open tous || fail "the space should open"
says "parents s'ouvre de nouveau"
[ "$(is_open guardian)" = t ] || fail "a Gadia account should open it"
[ "$(is_open pupil)" = f ] || fail "a space that the school has closed should stay closed"
[ "$(sql 'select count(*) from space_providers')" = 1 ] || fail "the ENT should stay"
[ "$(sql "select count(*) from security_events where kind = 'sign_in_methods_changed' and actor_id is null")" = 1 ] ||
  fail "the change should be in the log"
doctor_says "Attention *ENT"
gadia sign-in --open eleves || fail "a closed space should open when it is named"
[ "$(is_open pupil)" = t ] || fail "the space should be open"

echo "4. Mistakes"
refused "n'existe pas" sign-in --open cantine
refused "manque" sign-in --open
refused "option inconnue" sign-in --unknown
docker stop "$GADIA_PROJECT-web-1" >/dev/null
refused "gadia start" sign-in
doctor_says "Attention *ENT.*non vérifié"

echo "OK"
