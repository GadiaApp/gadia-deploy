#!/usr/bin/env bash
# Sets a mail server, with a password full of special characters.
# Usage: tests/mail.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_LOCAL_PORT=15433
password=" it's a \$ECRET \${HOME} \"phrase\" \\n #1 "

gadia() { "$root/cli/gadia" "$@" >"$work/out" 2>&1; }
answers() { printf '%s\n' "$@"; }
received() { docker logs "$GADIA_PROJECT-smtp" 2>&1; }
settings() { grep -E '^(SMTP_|MAIL_)' "$env" || true; }
doctor_says() {
  gadia doctor || true
  grep -q -- "$1" "$work/out" || fail "doctor should say: $1"
}

gadia install --yes --image "$image" --domain "$domain" --https proxy || fail "the installation should succeed"
doctor_says "OK *E-mail.*non réglé"
refused "ne sont pas réglés" mail --test paul@example.org

mkdir "$work/smtp"
printf '%s' "$password" >"$work/smtp/password"
cp "$root/tests/mail-server.mjs" "$work/smtp/"
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj "/CN=smtp" -addext "subjectAltName=DNS:smtp" \
  -keyout "$work/smtp/key.pem" -out "$work/smtp/cert.pem" 2>/dev/null
chmod -R a+rX "$work/smtp"
docker run -d --name "$GADIA_PROJECT-smtp" --network "${GADIA_PROJECT}_front" --network-alias smtp -u 0 \
  -v "$work/smtp:/smtp:ro" --entrypoint node "$image" /smtp/mail-server.mjs >/dev/null
cat >"$GADIA_DIR/compose.override.yml" <<END
x-trust: &trust
  environment: { NODE_EXTRA_CA_CERTS: /smtp/cert.pem }
  volumes: ["$work/smtp/cert.pem:/smtp/cert.pem:ro"]
services: { web: *trust, worker: *trust }
END
gadia start || fail "start"

echo "1. Settings that do not work are not saved"
cp "$env" "$work/before"
unchanged() { cmp -s "$env" "$work/before" || fail "the settings should not change"; }
if answers smtp 2 "" gadia "wrong secret" gadia@lycee.example paul@example.org | gadia mail; then fail "a wrong password should be refused"; fi
grep -q "identifiant ou le mot de passe est refusé" "$work/out" || fail "the reason should be given"
if grep -q "wrong secret" "$work/out"; then fail "the password should not be shown"; fi
unchanged
if answers absent.invalid 2 "" - gadia@lycee.example paul@example.org | gadia mail; then fail "an unknown server should be refused"; fi
grep -q "ne répond pas" "$work/out" || fail "the reason should be given"
unchanged
if answers smtp 2 "" gadia "$password" gadia@lycee.example refused@example.org | gadia mail; then fail "a refused address should stop"; fi
grep -q "destinataire" "$work/out" || fail "the reason should be given"
unchanged

mkdir "$work/broken"
printf '#!/bin/sh\nexit 1\n' >"$work/broken/mv"
chmod +x "$work/broken/mv"
if answers smtp 2 "" gadia "$password" gadia@lycee.example paul@example.org | PATH=$work/broken:$PATH gadia mail; then fail "a failed writing should stop"; fi
grep -q "n'ont pas pu être écrits" "$work/out" || fail "the reason should be given"
[ -z "$(find "$GADIA_DIR" -name "gadia.env?*")" ] || fail "no copy of the secrets should be left"
unchanged

echo "2. Settings that work are saved"
answers "https://smtp" smtp 2 99999 465 gadia "$password" "Gadia" gadia@lycee.example paul@example.org | gadia mail ||
  fail "the settings should be accepted"
grep -q "confirme que Gadia peut envoyer" < <(received) || fail "a message should be received"
[ "$(sed -n 's/^SMTP_PASSWORD=//p' "$env")" = "$password" ] || fail "the password should be written as it is"
[ "$(docker exec "$GADIA_PROJECT-worker-1" printenv SMTP_PASSWORD)" = "$password" ] ||
  fail "the worker should receive the password as it is"
[ "$(mode "$env")" = 600 ] || fail "the settings should stay private"
grep -q '"canSendMail":true' < <(request school) || fail "Gadia should send mail"
if grep -qF -- "$password" "$work/out"; then fail "the password should not be shown"; fi
doctor_says "OK *E-mail.*smtp"

echo "3. A message can be sent again, and the password kept"
before=$(received | wc -l)
gadia mail --test zoe@example.org || fail "the test should succeed"
[ "$(received | wc -l)" -gt "$before" ] || fail "another message should be received"
answers "" "" "" "" "" autre@lycee.example paul@example.org | gadia mail || fail "the other answers should be kept"
[ "$(settings | wc -l)" -eq 6 ] || fail "each setting should be written once"
[ "$(sed -n 's/^SMTP_PASSWORD=//p' "$env")" = "$password" ] || fail "the password should be kept"
grep -q '^MAIL_FROM=autre@lycee.example$' "$env" || fail "the sender should change"

echo "4. A server that stops is reported"
docker stop -t 0 "$GADIA_PROJECT-smtp" >/dev/null
doctor_says "Problème *E-mail.*ne répond pas"
refused "ne répond pas" mail --test zoe@example.org

echo "5. Mail can be turned off"
gadia mail --off || fail "mail should be turned off"
[ -z "$(settings)" ] || fail "no setting should be left"
grep -q '"canSendMail":false' < <(request school) || fail "Gadia should not send mail any more"
diff <(sort "$work/before") <(sort "$env") || fail "the other settings should remain"
refused "option inconnue" mail --unknown

echo "OK"
