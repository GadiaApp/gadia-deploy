#!/usr/bin/env bash
# Packs the chart for a version, with the exact image it runs.
# Usage: helm/package.sh <version> <digest of the image> <folder>
set -euo pipefail

version=$1 digest=$2 folder=$3
[[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || {
  echo "helm/package.sh: \"$digest\" is not a digest" >&2
  exit 64
}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp -R "$(dirname "$0")/gadia" "$work/gadia"
sed "s/^  digest: \"\"\$/  digest: \"$digest\"/" "$work/gadia/values.yaml" >"$work/values"
grep -qxF "  digest: \"$digest\"" "$work/values"
mv "$work/values" "$work/gadia/values.yaml"
helm package "$work/gadia" --version "$version" --app-version "$version" --destination "$folder" >/dev/null
rendered=$(helm template gadia "$folder/gadia-$version.tgz" --set domain=ecole.example.com --set secretName=gadia)
grep -qF "image: \"ghcr.io/gadiaapp/gadia@$digest\"" <<<"$rendered"
