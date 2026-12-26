#!/usr/bin/env bash
# Backs up to S3 and SFTP, and checks how the recovery key is given.
# Usage: tests/destinations.sh [image]
set -euo pipefail

image=${1:-gadia:dev}
# shellcheck source-path=SCRIPTDIR
. "$(dirname "$0")/common.sh"
export GADIA_LOCAL_PORT=25333
backup_env=$GADIA_DIR/backup.env

# Records the arguments given to Docker.
docker_path=$(command -v docker)
mkdir "$work/bin"
cat >"$work/bin/docker" <<END
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"$work/arguments"
exec "$docker_path" "\$@"
END
chmod +x "$work/bin/docker"
gadia() { PATH="$work/bin:$PATH" "$root/cli/gadia" "$@" >"$work/out" 2>&1; }

value() { sed -n "s/^$1=//p" "$backup_env"; }
address() { docker inspect "$1" --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}'; }
snapshots() { restic_in "$1" snapshots --json --tag gadia | grep -o '"short_id"' | wc -l | tr -d ' '; }

docker run -d --name "$GADIA_PROJECT-s3" -e AWS_ACCESS_KEY_ID=access-key-id -e AWS_SECRET_ACCESS_KEY=s3-very-secret \
  -e S3_BUCKET=backups chrislusf/seaweedfs:4.59 mini -dir=/data >/dev/null
docker build -q -t gadia-test-sftp "$root/tests/sftp" >/dev/null
docker run -d --name "$GADIA_PROJECT-sftp" gadia-test-sftp >/dev/null

gadia install --yes --image "$image" --domain "$domain" --https proxy || fail "the installation should succeed"

echo "1. A folder"
gadia backup --to "$work/one" --yes || fail "the backup should succeed"
password=$(value RESTIC_PASSWORD)

echo "2. S3, then SFTP, with the same key"
AWS_ACCESS_KEY_ID=access-key-id AWS_SECRET_ACCESS_KEY=s3-very-secret \
  gadia backup --to "s3:http://$(address "$GADIA_PROJECT-s3"):8333/backups/gadia" --yes || fail "S3 should work"
[ "$(value RESTIC_PASSWORD)" = "$password" ] || fail "the key should be the same"
gadia backup || fail "a second backup to S3 should work"
sftp=sftp:backup@$(address "$GADIA_PROJECT-sftp"):/backups/gadia
refused "authorized_keys" backup --to "$sftp" --yes
[[ $(value GADIA_BACKUP) = s3:* ]] || fail "the destination should not change"
docker cp -q "$GADIA_DIR/ssh/id_ed25519.pub" "$GADIA_PROJECT-sftp:/home/backup/.ssh/authorized_keys"
docker exec "$GADIA_PROJECT-sftp" chown backup /home/backup/.ssh/authorized_keys
gadia backup --to "$sftp" --yes || fail "SFTP should work"
if grep -q AWS "$backup_env"; then fail "the S3 access should be forgotten"; fi
gadia backup || fail "a second backup over SFTP should work"

echo "3. The key is shown once, and confirmed"
mv "$backup_env" "$work/backup.env"
printf 'XXXX\n' | gadia backup --to "$work/two" && fail "a wrong confirmation should be refused"
[ ! -e "$backup_env" ] || fail "the destination should not be set without confirmation"
mkfifo "$work/keys"
# Otherwise the key of the former try could be typed
: >"$work/out"
(
  exec 3<>"$work/keys"
  for _ in $(seq 1 100); do
    shown=$(grep -oE '([A-Z2-9]{4}-){7}[A-Z2-9]{4}' "$work/out" | head -1) || true
    [ -z "$shown" ] || break
    sleep 0.1
  done
  printf '%s\n' "${shown##*-}" >&3
  sleep 3
) &
gadia backup --to "$work/two" <"$work/keys" || fail "the backup should succeed"
wait
grep -q "$(value RESTIC_PASSWORD)" "$work/out" || fail "the key should be shown"
gadia backup --to "$work/two" --yes || fail "running it again should succeed"

echo "4. install can set the destination"
rm "$backup_env"
gadia install --yes --backup "$work/three" || fail "the installation should succeed"
[ "$(snapshots "$work/three")" = 1 ] || fail "the first backup should be done"

echo "5. No secret is shown or given as an argument"
printf '%s\n' "$password" s3-very-secret "$(value RESTIC_PASSWORD)" >"$work/secrets"
if grep -qFf "$work/secrets" "$work/arguments"; then fail "a secret was given as an argument"; fi
if grep -qFf "$work/secrets" "$work/all"; then fail "a secret was shown"; fi
sleep 2 # Docker removes them a little after their end
[ -z "$(docker ps -aq --filter "label=app.gadia.tool=$GADIA_PROJECT")" ] || fail "no container should be left"

echo "Everything works."
