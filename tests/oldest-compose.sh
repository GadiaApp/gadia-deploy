#!/usr/bin/env bash
# Runs a test with the oldest accepted version of Compose.
# Usage: tests/oldest-compose.sh update-failures.sh gadia:dev interrupted
set -euo pipefail

version=v2.30.0
config=$(mktemp -d)
trap 'rm -rf "$config"' EXIT
system=$(uname -s | tr '[:upper:]' '[:lower:]') machine=$(uname -m)
[ "$machine" != arm64 ] || machine=aarch64
name=docker-compose-$system-$machine
url=https://github.com/docker/compose/releases/download/$version/$name

DOCKER_HOST=$(docker context inspect --format '{{.Endpoints.docker.Host}}')
export DOCKER_HOST
mkdir "$config/cli-plugins"
buildx=${DOCKER_CONFIG:-$HOME/.docker}/cli-plugins/docker-buildx
if [ -e "$buildx" ]; then ln -s "$buildx" "$config/cli-plugins/"; fi
curl -fsSL -o "$config/$name" "$url"
curl -fsSL "$url.sha256" | (cd "$config" && { shasum -a 256 -c - || sha256sum -c -; }) >/dev/null
mv "$config/$name" "$config/cli-plugins/docker-compose"
chmod +x "$config/cli-plugins/docker-compose"
export DOCKER_CONFIG=$config
[ "$(docker compose version --short)" = "${version#v}" ] || { echo "FAILED: Compose $version should be used"; exit 1; }
"$(dirname "$0")/$1" "${@:2}"
