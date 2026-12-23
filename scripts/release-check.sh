#!/usr/bin/env bash
# Checks that a tag can be released, and prints its version.
# Usage: scripts/release-check.sh <tag>
set -euo pipefail
cd "$(dirname "$0")/.."

stop() {
  echo "release-check: $1" >&2
  exit 1
}
version=${1#v}
[[ $1 =~ ^v[0-9]+\.[0-9]+\.[0-9]+(-rc\.[0-9]+)?$ ]] || stop "\"$1\" must be v1.2.3 or v1.2.3-rc.1"
grep -qF "\"version\": \"$version\"" versions.json || stop "versions.json is for another version than $version"
grep -qxF "appVersion: \"$version\"" helm/gadia/Chart.yaml || stop "helm/gadia/Chart.yaml is for another version than $version"
git merge-base --is-ancestor HEAD origin/main || stop "this commit is not on main"
echo "$version"
