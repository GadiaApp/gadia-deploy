# shellcheck shell=bash disable=SC2154
# Settings of an outside service, used by the "gadia" command. They are tried
# before they are written. Secrets go through the standard input: never in the
# arguments, which other users of the server could read.

# try_settings <settings> <command of the application...>: runs it as if these
# settings were saved, and leaves the answer in $output
try_settings() {
  local code=0 settings=$1
  shift
  output=$(
    # shellcheck disable=SC2016
    printf '%s\n' "$settings" | compose exec -T -w /app web sh -c '
      while IFS= read -r line; do [ -z "$line" ] || export "$line"; done
      export NO_COLOR=1
      exec node ace.js "$@"
    ' sh "$@" 2>&1
  ) || code=$?
  output=$(printf '%s\n' "$output" | sed $'s/\x1b\\[[0-9;]*m//g')
  return $code
}

# save_settings <names> <settings>: replaces these names in one go, and never
# readable by others
save_settings() {
  (
    umask 077
    new=$ENV_FILE.new
    trap 'rm -f "$new"' EXIT
    { awk 1 "$ENV_FILE" | grep -Ev "^($1)=" && printf '%s' "$2"; } >"$new" &&
      flush "$new" && mv "$new" "$ENV_FILE"
  ) || die "les réglages n'ont pas pu être écrits dans $ENV_FILE."
  compose up -d --wait --wait-timeout "$TIMEOUT" --no-deps worker web || not_started
}
