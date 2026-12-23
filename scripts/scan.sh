#!/usr/bin/env bash
# Looks for known flaws in an image: fails on a critical one that has a fix.
# The exceptions, with their reasons, are in .grype.yaml.
# Usage: scripts/scan.sh <image of a registry> [platform]
set -euo pipefail
cd "$(dirname "$0")/.."

GRYPE=anchore/grype:v0.124.0@sha256:4a04a5aa499cf7b31034a7a64adc098d642ab35b76535db878503dfacf8e9a77
docker run --rm -v "$PWD/.grype.yaml:/.grype.yaml:ro" \
  -e GRYPE_REGISTRY_AUTH_AUTHORITY=ghcr.io -e GRYPE_REGISTRY_AUTH_USERNAME -e GRYPE_REGISTRY_AUTH_PASSWORD \
  "$GRYPE" "${SCAN_SOURCE:-registry}:$1" ${2:+--platform "$2"} -c /.grype.yaml --only-fixed --fail-on critical
