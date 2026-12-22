#!/bin/sh
# "exec" gives the place of this script to Node, which then receives the
# stop signal and can finish its work.
set -eu
cd /app

# The checks made at startup only exist in production
if [ "${NODE_ENV:-}" != production ]; then
  echo "NODE_ENV must be \"production\", as set by the image" >&2
  exit 64
fi

case "${1:-}" in
  web) exec node bin/server.js ;;
  worker) exec node ace.js worker ;;
  migrate) exec node ace.js migration:run --force ;;
  keys) exec node /usr/local/lib/gadia/keys.mjs ;;
  *)
    echo "Usage: docker run <options> gadia web | worker | migrate | keys" >&2
    exit 64
    ;;
esac
