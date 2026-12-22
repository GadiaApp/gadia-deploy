# shellcheck shell=bash disable=SC2154
# Shared by the tests of updates, after common.sh: images of other versions.

# next_version <version> <tag> [lines of Dockerfile]: with one more migration,
# and another file for Caddy
next_version() {
  mkdir -p "$work/next"
  cat >"$work/next/migration.js" <<'END'
import { BaseSchema } from '@adonisjs/lucid/schema'
export default class extends BaseSchema {
  async up() {
    this.schema.alterTable('proof', (table) => table.string('added').defaultTo('yes'))
  }
}
END
  cat >"$work/next/broken.js" <<'END'
import { BaseSchema } from '@adonisjs/lucid/schema'
export default class extends BaseSchema {
  static disableTransactions = true
  async up() {
    this.schema.raw("update proof set value = 'half migrated'")
    this.schema.raw('select * from does_not_exist')
  }
}
END
  cat >"$work/next/Dockerfile" <<END
FROM $image
USER root
COPY migration.js /app/database/migrations/2999000000000_add_column.js
RUN echo '# $1' >>/usr/local/share/gadia/compose/caddy/common.caddy && echo '# $1' >>/usr/local/share/gadia/cli/gadia
${3:-}
USER node
ENV APP_VERSION=$1
LABEL org.opencontainers.image.version="$1" test="$GADIA_PROJECT"
END
  docker build -q -t "$2" "$work/next" >/dev/null
}
remove_versions() { docker images -q --filter "label=test=$GADIA_PROJECT" | sort -u | xargs docker rmi -f; }
# shellcheck disable=SC2034 # used by common.sh
on_finish=remove_versions


value() { sql "select value from proof"; }
image_setting() { sed -n 's/^GADIA_IMAGE=//p' "$env"; }
secrets() { grep -Ev '^GADIA_IMAGE=' "$env" | sort; }
ready() { curl -fsS -o /dev/null "http://127.0.0.1:$GADIA_LOCAL_PORT/api/health/ready"; }
program() { (cd "$GADIA_DIR" && cat bin/gadia compose*.yml caddy/* systemd/* | cksum); }
started() { docker inspect "$GADIA_PROJECT-web-1" --format '{{.State.StartedAt}}'; }
write() {
  sql "drop table if exists proof; create table proof as select '$1' as value" 2>/dev/null
  in_files "mkdir -p files/files; echo '$1' >files/files/proof"
}
# Nothing is left of the update
clean() {
  local name
  for name in update program.previous restore.state gadia.env.previous gadia.env.restored gadia.env.new; do
    [ ! -e "$GADIA_DIR/$name" ] || fail "$name should be removed"
  done
  [ "$(docker exec "$GADIA_PROJECT-db-1" psql -U gadia -d postgres -Atc "select count(*) from pg_database where datname like 'gadia%'")" = 1 ] ||
    fail "only one database should be left"
  [ "$(in_files 'ls -A')" = files ] || fail "only one folder of files should be left"
}
