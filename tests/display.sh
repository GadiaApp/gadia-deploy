#!/usr/bin/env bash
# Tests the preparation of a Raspberry Pi in a folder, with false system commands.
# Usage: tests/display.sh
set -euo pipefail

cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/gadia-display.XXXXXX")
trap 'rm -rf "$work"' EXIT
export GADIA_DISPLAY_ROOT=$work/root
mkdir -p "$work/bin" "$work/root"
for name in apt-get systemctl useradd userdel udevadm plymouth-set-default-theme plymouthd pkill; do
  printf '#!/usr/bin/env bash\necho "%s $*" >>"%s/calls"\n' "$name" "$work" >"$work/bin/$name"
done
cat >"$work/bin/id" <<'END'
#!/usr/bin/env bash
[ "${1:-}" = -u ] && echo 1000
exit 1
END
cat >"$work/bin/curl" <<END
#!/usr/bin/env bash
case "\${*: -1}" in
  https://gadia.example.fr/api/school) cat "$work/school.json" ;;
  https://gadia.example.fr/api/display) cat "$work/code" ;;
  *) exit 9 ;;
esac
END
printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' >"$work/bin/timeout"
cat >"$work/bin/loginctl" <<END
#!/usr/bin/env bash
exit "\$(cat "$work/logind")"
END
cat >"$work/bin/cage" <<END
#!/usr/bin/env bash
exit "\$(cat "$work/cage")"
END
echo 0 >"$work/logind"
boot=$work/root/boot/firmware
mkdir -p "$boot"
echo 'console=serial0,115200 console=tty1 root=PARTUUID=ab-02 rootwait quiet' >"$boot/cmdline.txt"
cat >"$work/bin/plymouth" <<END
#!/usr/bin/env bash
if [ "\$1" = --ping ]; then exit 1; fi
exit "\$(cat "$work/plymouth" 2>/dev/null || echo 0)"
END
printf 401 >"$work/code"
cat >"$work/bin/busctl" <<END
#!/usr/bin/env bash
if grep -q "restart systemd-logind" "$work/calls"; then echo "b true"; else echo "b false"; fi
END
chmod +x "$work/bin/busctl"
chmod +x "$work"/bin/*
answer() { printf '{"success":true,"data":{"name":%s}}' "$1" >"$work/school.json"; }
export PATH=$work/bin:$PATH GADIA_DISPLAY_WAIT=0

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
refused --url https://gadia.example.fr --school Lycée

app=$work/root/opt/gadia-display
shows() { grep -qF "<h1>$1</h1>" "$app/wait.html" || fail "the page does not show: $1"; }

display/gadia-display install --url https://gadia.example.fr/ --rotate 90 >/dev/null 2>&1
shows Gadia
answer null
"$app/refresh"
shows Gadia
answer '"Lycée <A> & B"'
"$app/refresh"
shows 'Lycée &lt;A&gt; &amp; B'
rm "$work/school.json"
"$app/refresh" 2>/dev/null
shows 'Lycée &lt;A&gt; &amp; B'
grep -q 'const address = "https://gadia.example.fr";' "$app/wait.html" || fail "wrong address"
grep -q '^rotate=90$' "$app/browser" || fail "wrong rotation"
bash -n "$app/browser" || fail "the browser script is broken"
[ -x "$app/browser" ] || fail "the browser script cannot run"
grep -q '^Restart=always$' "$work/root/etc/systemd/system/gadia-display.service" || fail "no restart"
grep -q 'systemctl restart gadia-display.service' "$work/calls" || fail "not started"

jq -e '.TranslateEnabled == false' "$work/root/etc/chromium/policies/managed/gadia-display.json" >/dev/null ||
  fail "the browser would offer to translate"
pointer=$(od -An -v -tx1 "$app/cursors/default/cursors/left_ptr" | tr -d ' \n')
[ "$pointer" = "58637572100000000000010001000000""0200fdff180000001c000000""240000000200fdff18000000010000000100000001000000""00000000000000000000000000000000" ] ||
  fail "the pointer is not a transparent pixel: $pointer"

# What the person who installs it reads
install() { display/gadia-display install --url https://gadia.example.fr 2>&1; }
install >"$work/log"
grep -q "C'est prêt" "$work/log" || fail "it should be ready"
if grep -q Attention "$work/log"; then fail "a warning without a reason"; fi
echo 1 >"$work/logind"
printf 404 >"$work/code"
install >"$work/log"
grep -q "sudo reboot" "$work/log" || fail "it should ask for a restart"
grep -q "Mettez Gadia à jour" "$work/log" || fail "it should tell that the server is too old"
printf 000 >"$work/code"
install >"$work/log"
grep -q "ne répond pas" "$work/log" || fail "it should tell that the server does not answer"

# A session service that nobody can reach starts again, and only once
GADIA_DISPLAY_WAIT=0 "$app/session" || fail "the session is not repaired"
GADIA_DISPLAY_WAIT=0 "$app/session" || fail "a good session should be left alone"
[ "$(grep -c "restart systemd-logind" "$work/calls")" = 1 ] || fail "restarted without a reason"

# The start of the device: only the words that miss, on a single line
line=$(cat "$boot/cmdline.txt")
[ "$line" = "console=serial0,115200 console=tty3 root=PARTUUID=ab-02 rootwait quiet splash plymouth.ignore-serial-consoles loglevel=3 logo.nologo vt.global_cursor_default=0" ] ||
  fail "wrong start: $line"
[ "$(head -c 8 "$app/logo.png" | od -An -tx1 | tr -d ' \n')" = 89504e470d0a1a0a ] || fail "the logo is broken"

# A picture that does not open never holds the start of the device
echo 1 >"$work/plymouth"
install >"$work/log"
grep -q "textes du système restent" "$work/log" || fail "it should tell that there is no picture"
if grep -q splash "$boot/cmdline.txt"; then fail "a broken picture is used"; fi

# The keyboard only leaves the display when it is asked for
if grep -q '^options=(-d -s)$' "$app/start"; then fail "the terminal should be closed"; fi
display/gadia-display install --url https://gadia.example.fr --allow-terminal >/dev/null 2>&1
grep -q '^options=(-d -s)$' "$app/start" || fail "the terminal should be open"

# What the screen says when it cannot start
export GADIA_DISPLAY_SCREEN=$work/screen GADIA_DISPLAY_WAIT=0
code=0
env -u XDG_RUNTIME_DIR "$app/start" || code=$?
EXIT_STATUS=$code "$app/problem" 2>/dev/null
grep -q "erreur 1" "$work/screen" || fail "the screen does not tell about the session"
echo 1 >"$work/cage"
code=0
XDG_RUNTIME_DIR=/run "$app/start" || code=$?
EXIT_STATUS=$code "$app/problem" 2>/dev/null
grep -q "erreur 2" "$work/screen" || fail "the screen does not tell about the display"
rm "$work/screen"
EXIT_STATUS=0 "$app/problem"
[ ! -e "$work/screen" ] || fail "a problem without a reason"
echo 0 >"$work/cage"
XDG_RUNTIME_DIR=/run "$app/start" || fail "it should start"

display/gadia-display remove >/dev/null
[ ! -e "$app/browser" ] || fail "still there after its removal"
left=$(find "$work/root/etc/systemd/system" -type f)
[ -z "$left" ] || fail "units left: $left"
left=$(find "$work/root/etc" "$work/root/usr" "$app/cursors" -type f)
[ -z "$left" ] || fail "files left: $left"
grep -qx 'console=serial0,115200 console=tty1 root=PARTUUID=ab-02 rootwait quiet' "$boot/cmdline.txt" ||
  fail "the former start is not back"
echo "OK"
