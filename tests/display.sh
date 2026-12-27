#!/usr/bin/env bash
# Tests the preparation of a Raspberry Pi in a folder, with false system commands.
# Usage: tests/display.sh
set -euo pipefail

cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/gadia-display.XXXXXX")
trap 'rm -rf "$work"' EXIT
export GADIA_DISPLAY_ROOT=$work/root
mkdir -p "$work/bin" "$work/root"
for name in apt-get systemctl useradd userdel; do
  printf '#!/usr/bin/env bash\necho "%s $*" >>"%s/calls"\n' "$name" "$work" >"$work/bin/$name"
done
printf '#!/usr/bin/env bash\n[ "${1:-}" = -u ] && echo 1000\nexit 1\n' >"$work/bin/id"
chmod +x "$work"/bin/*
export PATH=$work/bin:$PATH

fail() {
  echo "FAILED: $1"
  exit 1
}
refused() {
  if display/gadia-display install "$@" >"$work/log" 2>&1; then fail "accepted: $*"; fi
  [ ! -e "$work/calls" ] || fail "changed something before it refused: $*"
}

refused
refused --url
refused --url http://gadia.example.fr
refused --url 'https://gadia.example.fr/";alert(1)//'
refused --url https://gadia.example.fr --rotate 45
refused --url https://gadia.example.fr --other 1

display/gadia-display install --url https://gadia.example.fr/ --school 'Lycée <A> & B' --rotate 90 >/dev/null
app=$work/root/opt/gadia-display
grep -q 'const address = "https://gadia.example.fr";' "$app/wait.html" || fail "wrong address"
grep -q '<h1>Lycée &lt;A&gt; &amp; B</h1>' "$app/wait.html" || fail "the name is not escaped"
grep -q '^rotate=90$' "$app/browser" || fail "wrong rotation"
bash -n "$app/browser" || fail "the browser script is broken"
[ -x "$app/browser" ] || fail "the browser script cannot run"
grep -q '^Restart=always$' "$work/root/etc/systemd/system/gadia-display.service" || fail "no restart"
grep -q 'systemctl restart gadia-display.service' "$work/calls" || fail "not started"

display/gadia-display remove >/dev/null
[ ! -e "$app/browser" ] || fail "still there after its removal"
echo "OK"
