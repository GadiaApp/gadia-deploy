#!/usr/bin/env bash
# Checks that anyone can download an image or a chart, without an account.
# Usage: scripts/public.sh <name@digest>
set -euo pipefail

nobody=$(mktemp -d)
trap 'rm -rf "$nobody"' EXIT
DOCKER_CONFIG=$nobody docker manifest inspect "$1" >/dev/null || {
  echo "::error::$1 is private. Make this package public in the settings of the organization, then run the failed jobs again."
  exit 1
}
