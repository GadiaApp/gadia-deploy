#!/usr/bin/env bash
# Checks what scripts/build.sh gives to Docker, without building anything.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fail() {
  echo "FAILED: $1"
  exit 1
}

mkdir -p "$work/bin" "$work/deploy/scripts"
cp "$root/scripts/build.sh" "$work/deploy/scripts/"
commit=$(printf 'a%.0s' {1..40})

# Takes the place of Docker: keeps the arguments and lists the local sources
cat >"$work/bin/docker" <<'END'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$OUT/arguments"
for argument in "$@"; do
  case "$argument" in *-source=/*) (cd "${argument#*=}" && find . -type f) ;; esac
done >"$OUT/files"
END
chmod +x "$work/bin/docker"
export OUT="$work" PATH="$work/bin:$PATH"

versions() { printf '{\n  "version": "%s",\n  "api": "%s",\n  "frontend": "%s"\n}\n' "$@" >"$work/deploy/versions.json"; }
build() { "$work/deploy/scripts/build.sh" "$@" >"$work/log" 2>&1; }

echo "1. The exact commits are built"
versions 1.0.0 "$commit" "$commit"
build || fail "the build should start"
grep -q "gadia-api.git#$commit" "$work/arguments" || fail "the commit should be given"
grep -qx "deploy-source=." "$work/arguments" || fail "the files of this repository should be given"

for name in "API_REVISION=$commit" "FRONTEND_REVISION=$commit"; do
  grep -qx "$name" "$work/arguments" || fail "$name should be written in the image"
done
grep -qx -- "--load" "$work/arguments" || fail "the image should be kept here"
IMAGE_OUTPUT=type=registry IMAGE_METADATA=$work/metadata build || fail "the build should start"
grep -qx "type=registry" "$work/arguments" || fail "the image should be sent"
if grep -qxE -- "--load|gadia:dev" "$work/arguments"; then fail "the image should not be kept here"; fi

echo "2. Anything but a full commit is refused"
for bad in "" main abc123; do
  rm -f "$work/arguments"
  versions 1.0.0 "$bad" "$commit"
  if build; then fail "\"$bad\" should be refused"; fi
  [ ! -e "$work/arguments" ] || fail "Docker should not be called"
  grep -q "api" "$work/log" || fail "the error should name api"
done

echo "3. Local sources hold no private file"
versions 1.0.0 "$commit" "$commit"
for name in gadia-api gadia; do
  git init -q "$work/$name"
  (cd "$work/$name" && mkdir config && touch app.ts removed.ts .env .env.example .env.production config/jwt.pem config/jwt.key config/jwt.b64)
  git -C "$work/$name" add app.ts removed.ts
  rm "$work/$name/removed.ts"
done
build --local || { cat "$work/log"; fail "the local build should start"; }
[ "$(sort -u "$work/files" | tr '\n' ' ')" = "./.env.example ./app.ts " ] || { cat "$work/files"; fail "unexpected files"; }
grep -q "APP_VERSION=1.0.0-local" "$work/arguments" || fail "the version should end with -local"
grep -qx "API_REVISION=local" "$work/arguments" || fail "no commit should be claimed"

echo "OK"
