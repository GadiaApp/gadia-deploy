#!/usr/bin/env bash
# Signs with the identity of the workflow that runs this: there is no key.
# Usage: scripts/sign.sh image <image@digest>
#        scripts/sign.sh file <file>, which writes <file>.sigstore.json
set -euo pipefail
cd "$(dirname "$0")/.."

COSIGN=$(sed -n 's/^COSIGN_IMAGE=//p' cli/signature.sh)
options=(--rm -u "$(id -u):$(id -g)" --tmpfs /tmp -e HOME=/tmp
  -e ACTIONS_ID_TOKEN_REQUEST_URL -e ACTIONS_ID_TOKEN_REQUEST_TOKEN)
case "$1" in
  image)
    docker run "${options[@]}" -v "${DOCKER_CONFIG:-$HOME/.docker}:/docker:ro" -e DOCKER_CONFIG=/docker \
      "$COSIGN" sign --yes "$2"
    ;;
  file)
    docker run "${options[@]}" -v "$(dirname "$2"):/files" "$COSIGN" \
      sign-blob --yes --bundle "/files/$(basename "$2").sigstore.json" "/files/$(basename "$2")" >/dev/null
    ;;
  *) exit 64 ;;
esac
