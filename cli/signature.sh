# shellcheck shell=bash disable=SC2034,SC2154
# The signature of the image, used by the "gadia" command. There is no key: it
# tells which workflow of GitHub made the image, for which version.
COSIGN_IMAGE=ghcr.io/sigstore/cosign/cosign:v3.1.7@sha256:14c59b6bf8c81a92558aef3628978860e0ca4997797cff8d1bb363d61266134d
OFFICIAL_IMAGE=ghcr.io/gadiaapp/gadia
SIGNED_BY=https://github.com/GadiaApp/gadia-deploy/.github/workflows/release.yml@refs/tags/v
SIGNED_FOR=https://token.actions.githubusercontent.com
# What this command already checked: "name result", one per line
checked='' skip_signature=''

is_official() { case "$1" in "$OFFICIAL_IMAGE" | "$OFFICIAL_IMAGE":* | "$OFFICIAL_IMAGE"@*) ;; *) return 1 ;; esac; }

# get_image <image>: downloads it and checks its signature, before anything of
# it runs. Leaves in $image_name how to name it from now on: with its digest,
# so that it always means the content that was checked.
get_image() {
  local downloaded='' digest version known
  image_name=$1
  if ! docker image inspect "$1" >/dev/null 2>&1; then
    docker pull -q "$1" >/dev/null 2>&1 || die "l'image $1 est introuvable. Indiquez-en une autre avec --image."
    downloaded=1
  fi
  # The one in place was checked when it was installed
  if [ "$1" = "$(setting GADIA_IMAGE)" ]; then return 0; fi
  known=$(printf '%s\n' "$checked" | awk -v name="$1" '$1 == name { print $2; exit }')
  if [ -n "$known" ]; then
    image_name=$known
    return 0
  fi
  if ! is_official "$1"; then
    warn "l'image $1 n'est pas une version publiée par Gadia. Son origine n'est pas vérifiée."
    checked=$checked$'\n'"$1 $1"
    return 0
  fi
  digest=$(docker image inspect "$1" --format '{{range .RepoDigests}}{{println .}}{{end}}' | grep "^$OFFICIAL_IMAGE@sha256:" | head -1) || digest=''
  case "$1" in *@sha256:*) digest=$OFFICIAL_IMAGE@${1##*@} ;; esac
  [ -n "$digest" ] || die "l'image $1 a été construite sur ce serveur : elle porte le nom des versions publiées, sans en être une."
  if [ -n "$skip_signature" ]; then
    warn "la signature de l'image n'est pas vérifiée."
  else
    say "Contrôle de la signature…"
    version=$(version_of "$1") || version=''
    check_signature "$digest" "$version" || {
      if [ -n "$downloaded" ]; then docker image rm "$1" >/dev/null 2>&1 || true; fi
      die "$signature_error"
    }
  fi
  image_name=$digest
  checked=$checked$'\n'"$1 $digest"$'\n'"$digest $digest"
}

# check_signature <image with its digest> <version>: leaves the cause of a
# refusal in $signature_error
check_signature() {
  local output kept=1
  local unreachable="la signature de l'image n'a pas pu être vérifiée, car un service est injoignable. Rien n'a changé. Ce serveur doit pouvoir joindre ghcr.io, pkg-containers.githubusercontent.com et tuf-repo-cdn.sigstore.dev (port 443). Si c'est impossible, ajoutez --skip-signature."
  signature_error="l'image $1 n'est pas une version de Gadia : sa signature est absente ou fausse. Ne l'utilisez pas. Rien n'a changé."
  [[ $2 =~ ^[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]] || return 1
  if ! docker image inspect "$COSIGN_IMAGE" >/dev/null 2>&1; then
    kept=''
    docker pull -q "$COSIGN_IMAGE" >/dev/null 2>&1 || {
      signature_error=$unreachable
      return 1
    }
  fi
  if output=$(docker run --rm --label "$TOOL_LABEL" --log-driver none --read-only --tmpfs /tmp -e HOME=/tmp \
    --cap-drop ALL --security-opt no-new-privileges "$COSIGN_IMAGE" verify \
    --certificate-identity "$SIGNED_BY$2" --certificate-oidc-issuer "$SIGNED_FOR" "$1" 2>&1); then
    signature_error=''
  else
    case "$output" in
      *"no signatures found"* | *"no matching"*) ;;
      *'Get "https://'* | *"dial tcp"* | *"TUF remote"* | *"tuf: failed"* | *[Tt]imeout* | *"deadline exceeded"* | *"connection re"* | *"x509: "* | *TOOMANYREQUESTS* | *"Too Many Requests"* | *"Service Unavailable"* | *"Bad Gateway"*)
        signature_error=$unreachable
        ;;
      *) signature_error="$signature_error Détail : $(printf '%s\n' "$output" | grep '^Error' | head -1 | cut -c1-300)" ;;
    esac
  fi
  # 200 MB, only used here
  [ -n "$kept" ] || docker image rm "$COSIGN_IMAGE" >/dev/null 2>&1 || true
  [ -z "$signature_error" ]
}
