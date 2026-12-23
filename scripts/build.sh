#!/usr/bin/env bash
# Builds the image gadia:dev from the commits of versions.json.
# With --local, uses the neighbouring folders ../gadia-api and ../gadia.
set -euo pipefail
cd "$(dirname "$0")/.."

value() { sed -n "s/.*\"$1\": \"\([^\"]*\)\".*/\1/p" versions.json; }

# A branch name, or nothing, would silently build something else
commit() {
  local commit
  commit=$(value "$1")
  if ! grep -qE '^[0-9a-f]{40}$' <<<"$commit"; then
    echo "versions.json: \"$1\" must be a full commit" >&2
    return 1
  fi
  echo "$commit"
}

version=$(value version)
if [ -z "$version" ]; then
  echo 'versions.json: "version" is missing' >&2
  exit 1
fi

case "${1:-}" in
  "")
    api_commit=$(commit api)
    frontend_commit=$(commit frontend)
    api="https://github.com/GadiaApp/gadia-api.git#$api_commit"
    frontend="https://github.com/GadiaApp/gadia.git#$frontend_commit"
    ;;
  --local)
    sources=$(mktemp -d)
    trap 'rm -rf "$sources"' EXIT
    version="$version-local"
    # Files known to git or not ignored, without settings and keys
    for name in gadia-api gadia; do
      mkdir "$sources/$name"
      git -C "../$name" ls-files -z --cached --others --exclude-standard |
        while IFS= read -r -d '' file; do
          case "${file##*/}" in
            .env.example) ;;
            .env* | *.pem | *.key | *.b64) continue ;;
          esac
          # A file deleted but still known to git
          if [ -e "../$name/$file" ]; then printf '%s\0' "$file"; fi
        done |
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
  --build-arg "APP_VERSION=$version" \
  --build-context deploy-source=. \
  --build-context "api-source=$api" \
  --build-context "frontend-source=$frontend"
