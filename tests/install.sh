#!/usr/bin/env bash
# Installs Gadia with the command, in a temporary folder.
# Usage: tests/install.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"

# Records the arguments given to Docker. With BREAK_UP=1, "compose up" fails,
# as if the installation had been interrupted.
docker_path=$(command -v docker)
mkdir "$work/bin"
cat >"$work/bin/docker" <<END
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$work/arguments"
case "\${BREAK_UP:-} \$*" in "1 compose "*" up "*) exit 130 ;; esac
exec "$docker_path" "\$@"
END
chmod +x "$work/bin/docker"

gadia() { PATH="$work/bin:$PATH" "$root/cli/gadia" "$@" >"$work/out" 2>&1; }

# refused <expected message> <arguments...>
refused() {
  local expected=$1 code=0
  shift
  gadia "$@" </dev/null || code=$?
  [ "$code" != 0 ] || fail "\"$*\" should be refused"
  grep -qi -- "$expected" "$work/out" || fail "the message should mention: $expected"
  cat "$work/out" >>"$work/all"
}

mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
secrets() { grep -E '^(APP_KEY|MFA_KEY_BASE64|JWT_[A-Z_0-9]+|DB_PASSWORD)=' "$env" | sort; }
sql() { docker exec "$GADIA_PROJECT-db-1" psql -U gadia -d gadia -Atc "$1"; }
answers() {
  curl -ks -o /dev/null -w '%{http_code}' --resolve "$domain:$GADIA_HTTPS_PORT:127.0.0.1" \
    "https://$domain:$GADIA_HTTPS_PORT/api/health/ready"
}

# certificate <name> <domain> <start> <end>
certificate() {
  mkdir -p "$work/ca-$1"
  : >"$work/ca-$1/index"
  echo 01 >"$work/ca-$1/serial"
  cat >"$work/ca-$1/conf" <<END
[ca]
default_ca = ca
[ca]
database = $work/ca-$1/index
new_certs_dir = $work/ca-$1
default_md = sha256
policy = policy
serial = $work/ca-$1/serial
x509_extensions = extensions
[policy]
commonName = supplied
[extensions]
subjectAltName = DNS:$2
[req]
distinguished_name = name
[name]
END
  openssl req -new -newkey rsa:2048 -nodes -subj "/CN=$2" -config "$work/ca-$1/conf" \
    -keyout "$work/$1.key" -out "$work/$1.csr" 2>/dev/null
  openssl ca -batch -selfsign -notext -config "$work/ca-$1/conf" -keyfile "$work/$1.key" \
    -in "$work/$1.csr" -out "$work/$1.pem" -startdate "$3" -enddate "$4" 2>/dev/null
}
certificate good "$domain" 20200101000000Z 20991231235959Z
certificate other autre.example.com 20200101000000Z 20991231235959Z
certificate expired "$domain" 20200101000000Z 20200201000000Z
files=(--https files --cert "$work/good.pem" --key "$work/good.key")

echo "1. Bad answers are refused, and nothing is written"
refused "commande" unknown
refused "pas installé" start
refused "domaine" install --yes --image "$image" --https proxy
for bad in "http://$domain" "ecole example.com" "ecole.example.com;id" "ecole" "-a.example.com" "a..example.com"; do
  refused "domaine" install --yes --image "$image" --https proxy --domain "$bad"
done
refused "https" install --yes --image "$image" --domain "$domain" --https maybe
refused "autre.example.com" install --yes --image "$image" --domain "$domain" --https files --cert "$work/other.pem" --key "$work/other.key"
refused "expir" install --yes --image "$image" --domain "$domain" --https files --cert "$work/expired.pem" --key "$work/expired.key"
refused "clé" install --yes --image "$image" --domain "$domain" --https files --cert "$work/good.pem" --key "$work/other.key"
refused "introuvable" install --yes --image "$image" --domain "$domain" --https files --cert "$work/absent.pem" --key "$work/good.key"
refused "image" install --yes --image gadia:absent --domain "$domain" --https proxy
docker run -d --name "$GADIA_PROJECT-busy" -p "$GADIA_HTTPS_PORT:3333" --entrypoint sleep "$image" 300 >/dev/null
refused "port $GADIA_HTTPS_PORT" install --yes --image "$image" --domain "$domain" "${files[@]}"
docker rm -f "$GADIA_PROJECT-busy" >/dev/null
[ ! -e "$env" ] || fail "no setting should be written"

echo "2. An interrupted installation can be run again"
if BREAK_UP=1 gadia install --yes --image "$image" --domain "$domain" "${files[@]}"; then fail "the installation should stop"; fi
[ "$(mode "$env")" = 600 ] || fail "the settings should be private"
secrets >"$work/secrets"
[ "$(wc -l <"$work/secrets")" -eq 5 ] || fail "five secrets should be written"
gadia install --yes --image "$image" --domain "$domain" "${files[@]}" || fail "the installation should succeed"
cat "$work/out" >>"$work/all"
[ "$(answers)" = 200 ] || fail "Gadia should answer"
grep -q "https://$domain" "$work/out" || fail "the address should be shown"

echo "3. A second installation keeps the secrets and the data"
sql "create table kept as select 1 as id" >/dev/null
echo "GDPR_RETENTION_DAYS=90" >>"$env"
echo 'services: {}' >"$GADIA_DIR/compose.override.yml"
gadia install --yes --image "$image" || fail "the installation should succeed again"
cat "$work/out" >>"$work/all"
secrets | cmp -s - "$work/secrets" || fail "the secrets should not change"
grep -q "^GDPR_RETENTION_DAYS=90$" "$env" || fail "the other settings should remain"
grep -q "^GADIA_DOMAIN=$domain$" "$env" || fail "the domain should remain"
[ "$(sql 'select id from kept')" = 1 ] || fail "the data should remain"
[ "$(cat "$GADIA_DIR/compose.override.yml")" = 'services: {}' ] || fail "the override should remain"
[ "$(mode "$env")" = 600 ] || fail "the settings should stay private"

echo "4. Stop, start and logs"
gadia stop || fail "stop"
[ "$(answers || true)" = 000 ] || fail "Gadia should be stopped"
gadia start || fail "start"
[ "$(answers)" = 200 ] || fail "Gadia should answer again"
[ "$(sql 'select id from kept')" = 1 ] || fail "the data should remain"
gadia logs worker || fail "logs"
grep -q "Starting worker" "$work/out" || fail "the logs of the worker should be shown"
refused "service" logs unknown

echo "5. The installed command works from its folder"
"$GADIA_DIR/bin/gadia" logs web >"$work/out" 2>&1 || fail "the installed command should work"

echo "6. Lost settings are never replaced"
mv "$env" "$work/saved"
refused "gadia.env" install --yes --image "$image" --domain "$domain" "${files[@]}"
[ ! -e "$env" ] || fail "no new settings should be written"
mv "$work/saved" "$env"

echo "7. Questions can be answered with the keyboard"
printf '%s\n' "http://bad" "Lycee.Example.com" "3" | gadia install --image "$image" || fail "the answers should be accepted"
cat "$work/out" >>"$work/all"
grep -q "^GADIA_DOMAIN=lycee.example.com$" "$env" || fail "the domain should change"
curl -fs -o /dev/null "http://127.0.0.1:$GADIA_LOCAL_PORT/api/health/ready" || fail "the local port should answer"
secrets | cmp -s - "$work/secrets" || fail "the secrets should not change"

echo "8. No secret is shown or given as an argument"
cut -d= -f2- "$work/secrets" >"$work/values"
if grep -qF -f "$work/values" "$work/all"; then fail "a secret was shown"; fi
if grep -qF -f "$work/values" "$work/arguments"; then fail "a secret was given as an argument"; fi

echo "OK"
