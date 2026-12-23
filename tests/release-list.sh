#!/usr/bin/env bash
# Writes the list of versions of a release.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() {
  echo "FAILED: $1"
  [ ! -s "$work/errors" ] || cat "$work/errors"
  exit 1
}
image=ghcr.io/gadiaapp/gadia@sha256:$(printf 'a%.0s' {1..64})
other=ghcr.io/gadiaapp/gadia@sha256:$(printf 'b%.0s' {1..64})
# add <former list or nothing> <version> <image> <from>: leaves the list in $work/list
add() { node "$root/scripts/release-list.mjs" "$@" >"$work/list" 2>"$work/errors"; }
read_list() { node -e 'const { versions } = JSON.parse(require("node:fs").readFileSync(process.argv[1])); console.log(versions.map((v) => v[process.argv[2]]).join(" "))' "$work/list" "$1"; }

echo "1. The first version, then others in any order"
add "" 0.1.0 "$image" 0.0.0 || fail "the first list should be written"
[ "$(read_list version)" = 0.1.0 ] || fail "it should hold the version"
[ "$(read_list notes)" = https://github.com/GadiaApp/gadia-deploy/releases/tag/v0.1.0 ] || fail "it should link to the notes"
cp "$work/list" "$work/former"
add "$work/former" 0.10.0 "$image" 0.2.0 || fail "a version should be added"
cp "$work/list" "$work/former"
add "$work/former" 0.2.0 "$image" 0.1.0 || fail "a version should be added"
[ "$(read_list version)" = "0.1.0 0.2.0 0.10.0" ] || fail "the versions should be in order"
[ "$(read_list from)" = "0.0.0 0.1.0 0.2.0" ] || fail "the steps should be kept"

echo "2. The same version again replaces the former one"
cp "$work/list" "$work/former"
add "$work/former" 0.2.0 "$other" 0.1.0 || fail "it should be accepted"
[ "$(read_list version)" = "0.1.0 0.2.0 0.10.0" ] || fail "it should appear once"
[ "$(read_list image)" = "$image $other $image" ] || fail "it should have the new image"

names() { node "$root/scripts/stable-names.mjs" "$work/list" "$1" 2>"$work/errors"; }
cp "$work/list" "$work/former"
add "$work/former" 0.2.1 "$image" 0.1.0 || fail "a correction should be added"
[ "$(names 0.10.0)" = "$image 0.10 stable" ] || fail "the last version should be stable"
[ "$(names 0.2.1)" = "$image 0.2" ] || fail "a correction of an old version should not be stable"
[ "$(names 0.2.0)" = "$other" ] || fail "an old version should not take any name"
if names 9.9.9; then fail "an unknown version should be refused"; fi

echo "3. Anything else is refused, and nothing is written"
refused() {
  if add "$@"; then fail "\"$*\" should be refused"; fi
  [ ! -s "$work/list" ] || fail "nothing should be written"
}
refused "" 0.3.0-rc.1 "$image" 0.1.0
refused "" 0.3.0 ghcr.io/gadiaapp/gadia:0.3.0 0.1.0
refused "" 0.3.0 "evil.example.com/gadia@${image#*@}" 0.1.0
refused "" 0.3.0 "$image" 0.4.0
refused "" 0.3.0 "$image" ""
refused "$work/absent" 0.3.0 "$image" 0.1.0
for former in '' 'not json' '{"format":2,"versions":[]}' '{"format":1}' '{"format":1,"versions":[{"version":"0.1.0"}]}'; do
  printf '%s' "$former" >"$work/former"
  refused "$work/former" 0.3.0 "$image" 0.1.0
done

echo "OK"
