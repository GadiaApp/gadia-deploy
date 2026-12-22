#!/usr/bin/env bash
# Runs independent tests at the same time, and fails when one of them does.
# Usage: tests/parallel.sh "update.sh" "update-failures.sh gadia:dev version"
set -euo pipefail

folder=$(cd "$(dirname "$0")" && pwd)
logs=$(mktemp -d)
trap 'rm -rf "$logs"' EXIT
code=0 pids=()
for test in "$@"; do
  # shellcheck disable=SC2086 # a test and its arguments
  "$folder"/$test >"$logs/${#pids[@]}" 2>&1 &
  pids+=($!)
done
n=0
for test in "$@"; do
  result=OK
  wait "${pids[$n]}" || result=FAILED code=1
  echo "== $test: $result"
  cat "$logs/$n"
  n=$((n + 1))
done
exit $code
