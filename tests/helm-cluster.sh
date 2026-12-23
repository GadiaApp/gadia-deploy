#!/usr/bin/env bash
# A temporary cluster for the tests of the chart. Its settings only go in
# $GADIA_KUBECONFIG: those of the user are never read or changed.
# Usage: export GADIA_KUBECONFIG=$(mktemp)
#        tests/helm-cluster.sh start [image]; tests/helm.sh; tests/helm-cluster.sh stop
set -euo pipefail

kind_version=v0.33.0
node=kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5
gateway_api=https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.1/standard-install.yaml
root=$(cd "$(dirname "$0")/.." && pwd)
name=${GADIA_CLUSTER:-gadia-test}
image=${2:-gadia:dev}
export KUBECONFIG=${GADIA_KUBECONFIG:?}

folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
kind() {
  if [ ! -x "$folder/kind" ]; then
    local file
    file=kind-$(uname -s | tr '[:upper:]' '[:lower:]')-$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')
    local url=https://github.com/kubernetes-sigs/kind/releases/download/$kind_version/$file
    curl -fsSL -o "$folder/$file" "$url"
    curl -fsSL "$url.sha256sum" | (cd "$folder" && { shasum -a 256 -c - || sha256sum -c -; }) >/dev/null
    mv "$folder/$file" "$folder/kind"
    chmod +x "$folder/kind"
  fi
  "$folder/kind" "$@"
}

case "${1:-}" in
  start)
    kind create cluster --name "$name" --image "$node" --wait 90s
    # Not "kind load", which fails with the image store of recent versions of Docker
    docker save "$image" | docker exec -i "$name-control-plane" ctr --namespace k8s.io images import --digests --snapshotter overlayfs - >/dev/null
    kubectl apply --server-side -f "$gateway_api" >/dev/null
    # Certificates of the database, whose authority the chart must check
    (
      cd "$folder"
      openssl req -x509 -sha256 -newkey rsa:2048 -nodes -days 2 -subj "/CN=Test authority" -keyout ca.key -out ca.pem
      openssl req -new -newkey rsa:2048 -nodes -subj "/CN=database" -keyout tls.key -out request
      echo "subjectAltName=DNS:database.services.svc.cluster.local" >extensions
      openssl x509 -req -sha256 -in request -CA ca.pem -CAkey ca.key -set_serial 1 -days 2 -extfile extensions -out tls.crt
    ) 2>/dev/null
    kubectl create namespace services >/dev/null
    kubectl -n services create secret generic database --from-file="$folder/ca.pem" --from-file="$folder/tls.key" --from-file="$folder/tls.crt" >/dev/null
    kubectl apply -f "$root/tests/helm-services.yaml" >/dev/null
    kubectl -n services rollout status deployment --timeout 180s
    ;;
  stop) kind delete cluster --name "$name" ;;
  *)
    echo "Usage: tests/helm-cluster.sh start [image] | stop" >&2
    exit 64
    ;;
esac
