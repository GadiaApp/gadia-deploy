#!/usr/bin/env bash
# Breaks an installation in several ways: "status" and "doctor" must name
# each cause. Usage: tests/doctor.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_HTTP_PORT=38080 GADIA_HTTPS_PORT=38443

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
expect 0 doctor "OK *Base de données" "OK *Stockage" "OK *Certificat" "Attention *DNS"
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
expect 1 doctor "Problème *Services.*web"
service start web

echo "6. The settings can be read by everyone"
chmod 644 "$env"
expect 1 doctor "Problème *Réglages" "chmod 600"
chmod 600 "$env"

echo "7. The certificate expires soon"
self_signed 10
apply_certificate
expect 0 doctor "Attention *Certificat.*jours"

echo "8. The certificate is missing"
service stop caddy
expect 1 doctor "Problème *Services.*caddy" "Problème *Certificat"
service start caddy

echo "9. Everything works again"
expect 0 status
expect 0 doctor

echo "OK"
