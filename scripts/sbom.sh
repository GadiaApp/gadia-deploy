#!/usr/bin/env bash
# Prints the components of an image, in the SPDX format.
# Usage: scripts/sbom.sh <image of a registry> <amd64|arm64>
set -euo pipefail

SYFT=anchore/syft:v1.58.0@sha256:1be4f32a53fdf0e20751603b88a26853044648089a017cc5cad7f5778a9fda03
docker run --rm -v "${DOCKER_CONFIG:-$HOME/.docker}:/docker:ro" -e DOCKER_CONFIG=/docker \
  "$SYFT" -q "registry:$1" --platform "linux/$2" -o spdx-json
