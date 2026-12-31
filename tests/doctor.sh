#!/usr/bin/env bash
# Breaks an installation in several ways: "status" and "doctor" must name
# each cause. Usage: tests/doctor.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_HTTP_PORT=26080 GADIA_HTTPS_PORT=26443

gadia() { "$root/cli/gadia" "$@" >"$work/out" 2>&1; }
service() { docker "$1" "$GADIA_PROJECT-$2-1" >/dev/null; }

# expect <code> <command> <expected texts...>
expect() {
  local expected=$1 command=$2 code=0 text
  shift 2
  gadia "$command" || code=$?
  [ "$code" = "$expected" ] || fail "$command should exit with $expected, not $code"
  for text in "$@"; do grep -q -- "$text" "$work/out" || fail "$command should say: $text"; done
}

self_signed() {
  openssl req -x509 -newkey rsa:2048 -nodes -days "$1" -subj "/CN=$domain" \
    -addext "subjectAltName=DNS:$domain" -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
}
apply_certificate() {
  gadia install --yes --image "$image" --domain "$domain" --https files --cert "$work/cert.pem" --key "$work/key.pem" ||
    fail "the installation should succeed"
}

echo "1. Nothing is installed"
expect 1 status "pas installé"
expect 1 doctor "pas installé"

echo "2. Everything works"
self_signed 90
apply_certificate
version=$(docker image inspect "$image" --format '{{index .Config.Labels "org.opencontainers.image.version"}}')
expect 0 status "$version" "https://$domain" "web *en marche" "worker *en marche" "db *en marche" "caddy *en marche"
expect 1 doctor "Problème *Sauvegardes.*aucune destination" "gadia backup --to" "Problème *Administrateur.*aucun" "OK *E-mail.*non réglé" "OK *Solveur.*non réglé" "OK *ENT.*non réglé"
printf '%s\n' Jade Brun | gadia admin || fail "an administrator should be created"
expect 0 status "Sauvegarde : aucune" "Attention.*sauvegard"
gadia backup --to "$work/backups" --yes || fail "the backup should succeed"
expect 0 status "Sauvegarde : .*$(date +%Y)"
expect 0 doctor "Attention *Sauvegardes.*disque de ce serveur" "OK *Base de données" "OK *Stockage" "OK *Certificat" "Attention *DNS"
if grep -q "Problème" "$work/out"; then fail "no problem should be reported"; fi

echo "3. The worker is stopped"
service stop worker
expect 1 status "worker *arrêté"
expect 1 doctor "Problème *Services.*worker" "gadia start"
service start worker

echo "4. The database is stopped"
service stop db
expect 1 status "db *arrêté"
expect 1 doctor "Problème *Services.*db" "Problème *Base de données"
service start db

echo "5. The web server is stopped"
service stop web
expect 1 doctor "Problème *Services.*web" "Certificat.*non vérifié"
service start web

echo "6. The settings can be read by everyone"
chmod 644 "$env"
expect 1 doctor "Problème *Réglages" "chmod 600"
chmod 600 "$env"

echo "7. The certificate expires soon"
self_signed 10
apply_certificate
expect 0 doctor "Attention *Certificat.*jours"

echo "8. The certificate does not suit"
sed -i.bak 's/^GADIA_DOMAIN=.*/GADIA_DOMAIN=lycee.example.com/' "$env"
expect 1 doctor "Problème *Certificat" "gadia start"
gadia start || fail "start"
grep -q "pas encore accessible" "$work/out" || fail "start should not promise a working address"
expect 1 doctor "Problème *Certificat.*ne couvre pas lycee.example.com"
mv "$env.bak" "$env"
openssl req -new -newkey rsa:2048 -nodes -subj "/CN=leaf" -keyout "$work/leaf.key" -out "$work/leaf.csr" 2>/dev/null
openssl x509 -req -in "$work/leaf.csr" -CA "$work/cert.pem" -CAkey "$work/key.pem" -set_serial 7 -days 90 \
  -extfile <(printf 'subjectAltName=DNS:%s' "$domain") -out "$work/leaf.pem" 2>/dev/null
gadia install --yes --https files --cert "$work/leaf.pem" --key "$work/leaf.key" || fail "the installation should succeed"
grep -q "Attention.*intermédiaire" "$work/out" || fail "install should warn about the missing intermediate"
expect 0 doctor "Attention *Certificat.*intermédiaire"

echo "9. The worker crashes in a loop"
cat >"$GADIA_DIR/compose.override.yml" <<END
services:
  worker: { entrypoint: [sh, -c, "sleep 1; exit 1"] }
END
if GADIA_TIMEOUT=15 gadia start; then fail "start should report the failure"; fi
for _ in $(seq 1 15); do expect 1 status; done
rm "$GADIA_DIR/compose.override.yml"
gadia start || fail "start"

echo "10. The certificate is missing"
service stop caddy
expect 1 doctor "Problème *Services.*caddy" "Problème *Certificat"
service start caddy

echo "11. The backups stop"
state=$GADIA_DIR/backup.state
cp "$state" "$work/state"
echo "success=$(($(date +%s) - 49 * 3600))" >"$state"
expect 1 doctor "Problème *Sauvegardes.*48 heures"
expect 0 status "Attention.*48 heures"
cp "$work/state" "$state"
mv "$work/backups" "$work/away"
if gadia backup; then fail "the backup should fail"; fi
expect 1 doctor "Problème *Sauvegardes.*introuvable"
expect 0 status "échoué"
mv "$work/away" "$work/backups"
gadia backup || fail "the backup should succeed"

echo "12. Everything works again"
for _ in $(seq 1 30); do
  if gadia status; then break; fi
  sleep 1
done
expect 0 status
expect 0 doctor

echo "OK"
