#!/usr/bin/env bash
# Builds the image gadia:dev from the commits of versions.json.
# With --local, uses the neighbouring folders ../gadia-api and ../gadia.
set -euo pipefail
cd "$(dirname "$0")/.."

value() { sed -n "s/.*\"$1\": \"\(.*\)\".*/\1/p" versions.json; }

case "${1:-}" in
  "")
    api="https://github.com/GadiaApp/gadia-api.git#$(value api)"
    frontend="https://github.com/GadiaApp/gadia.git#$(value frontend)"
    ;;
  --local)
    sources=$(mktemp -d)
    trap 'rm -rf "$sources"' EXIT
    # Only the files known to git or not ignored: never a .env file
    for name in gadia-api gadia; do
      mkdir "$sources/$name"
      git -C "../$name" ls-files -z --cached --others --exclude-standard |
        tar -C "../$name" --null -T - -cf - | tar -C "$sources/$name" -xf -
    done
    api="$sources/gadia-api"
    frontend="$sources/gadia"
    ;;
  *)
    echo "Usage: scripts/build.sh [--local]" >&2
    exit 64
    ;;
esac

docker buildx build image --load --tag gadia:dev \
  --build-arg "APP_VERSION=$(value version)" \
  --build-context "api-source=$api" \
  --build-context "frontend-source=$frontend"
