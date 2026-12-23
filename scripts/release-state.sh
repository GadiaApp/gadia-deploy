#!/usr/bin/env bash
# Prints what GitHub knows of a release: none, draft or published. An error is
# never taken for an absence. Usage: scripts/release-state.sh <tag>
set -euo pipefail

# The list also holds the drafts, for who can write
found=$(gh api --paginate "repos/$GITHUB_REPOSITORY/releases" --jq ".[] | select(.tag_name == \"$1\") | .draft")
case "$found" in
  '') echo none ;;
  true) echo draft ;;
  *) echo published ;;
esac
