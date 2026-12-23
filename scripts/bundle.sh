#!/usr/bin/env bash
# Writes the "gadia" command as a single file that installs the given image.
# Usage: scripts/bundle.sh <image> <file>
set -euo pipefail
cd "$(dirname "$0")/.."

[ $# = 2 ] || {
  echo "Usage: scripts/bundle.sh <image> <file>" >&2
  exit 64
}
# The same function as the one that writes the installed command
eval "$(sed -n '/^bundle() {$/,/^}$/p' cli/gadia)"
bundle cli >"$2"
awk -v image="$1" '/^DEFAULT_IMAGE=$/ { print $0 image; found++; next } { print } END { exit found != 1 }' "$2" >"$2.new"
mv "$2.new" "$2"
chmod 755 "$2"
