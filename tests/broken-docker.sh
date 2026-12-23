# shellcheck shell=bash disable=SC2154
# Shared by the tests of failures, after common.sh: "docker" and "mv" that break
# the command at a chosen point.

# At the first call that contains $AT: DO=kill the command,
# DO=full (the disk of the settings), DO=fail this call
mkdir "$work/bin"
for tool in docker mv; do
  path=$(command -v "$tool")
  cat >"$work/bin/$tool" <<END
#!/usr/bin/env bash
if [ -n "\${AT:-}" ] && [ ! -e "$work/reached" ] && [[ "\$*" == *\$AT* ]]; then
  touch "$work/reached"
  case "\$DO" in
    kill) read -r pid _ <"$GADIA_DIR/.lock/pid" && kill -9 "\$pid" && exit 137 ;;
    full) mkdir -p "$GADIA_DIR/restore.state.new" "$GADIA_DIR/gadia.env.previous.new" ;;
    fail) exit 1 ;;
  esac
fi
exec "$path" "\$@"
END
  chmod +x "$work/bin/$tool"
done
gadia() { PATH="$work/bin:$PATH" "$root/cli/gadia" "$@" >"$work/out" 2>&1; }

# broken <kill|full|fail> <pattern> <arguments...>
broken() {
  local do=$1 at=$2
  shift 2
  rm -f "$work/reached"
  if DO=$do AT=$at gadia "$@"; then fail "\"$*\" should not succeed"; fi
  [ -e "$work/reached" ] || fail "the command never reached: $at"
}
