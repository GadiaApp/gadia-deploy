#!/usr/bin/env bash
# Tests the preparation of a Raspberry Pi in a folder, with false system commands.
# Usage: tests/display.sh
set -euo pipefail

cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/gadia-display.XXXXXX")
trap 'rm -rf "$work"' EXIT
export GADIA_DISPLAY_ROOT=$work/root
mkdir -p "$work/bin" "$work/root"
for name in apt-get dpkg dpkg-query useradd userdel udevadm plymouth-set-default-theme plymouthd pkill; do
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
  https://api.github.com/*) cat "$work/releases" ;;
  */releases/latest) cat "$work/latest" ;;
  */releases/download/*) echo "\${*: -1}" >>"$work/downloads" && cp "$work/published/\$(basename "\${*: -1}")" "\${*: -2:1}" ;;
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
cat >"$work/bin/systemctl" <<END
#!/usr/bin/env bash
echo "systemctl \$*" >>"$work/calls"
if [ "\$1" = show ]; then cat "$work/restarts"; fi
END
echo 0 >"$work/restarts"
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

# The hours without a picture: only the page of Gadia is obeyed
state=$work/state
mkdir "$state"
touch "$work/cec0"
says() { echo "[1:2:0101/1.2:INFO:CONSOLE:1] \"gadia-display-power:$1\", source: $2 (1)"; }
cat >"$work/bin/chromium" <<END
#!/usr/bin/env bash
cat "$work/said"
exit "\$(cat "$work/browser" 2>/dev/null || echo 0)"
END
cat >"$work/bin/wlr-randr" <<END
#!/usr/bin/env bash
if [ \$# = 0 ]; then printf 'HDMI-A-1 "TV"\n  Enabled: yes\n'; else echo "\$*" >>"$work/power"; fi
END
cat >"$work/bin/cec-ctl" <<END
#!/usr/bin/env bash
echo "\${*: -1}" >>"$work/power"
END
chmod +x "$work"/bin/*
page=https://gadia.example.fr/ecran/main.js
browse() {
  : >"$work/power"
  GADIA_DISPLAY_STATE=$state GADIA_DISPLAY_CEC=$work/cec0 "$app/browser" 2>"$work/log" || true
}
says off https://other.example.fr/main.js >"$work/said"
browse
[ ! -s "$work/power" ] || fail "another page turns the screen off"
{ says on "$page" && says off "$page" && says off "$page" && says on "$page"; } >"$work/said"
browse
[ "$(cat "$work/power")" = "--standby
--output HDMI-A-1 --off
--output HDMI-A-1 --on --preferred --transform normal
--image-view-on" ] || fail "wrong orders: $(cat "$work/power")"
[ ! -e "$state/keep-picture" ] || fail "a good browser is taken for a broken one"

# A browser that stops with its screen keeps it the next time
says off "$page" >"$work/said"
echo 1 >"$work/browser"
browse
browse
[ "$(cat "$work/power")" = --standby ] || fail "the screen is cut again: $(cat "$work/power")"

# The updates of every night
grep -q 'systemctl enable --now .*gadia-display-update.timer' "$work/calls" || fail "no updates"
mkdir "$work/published"
publish() {
  echo "https://github.com/GadiaApp/gadia-deploy/releases/tag/v$1" >"$work/latest"
  sed "s/^VERSION=dev$/VERSION=$1/" display/gadia-display >"$work/published/gadia-display"
  echo signature >"$work/published/gadia-display.sigstore.json"
}
installed() { sed -n 's/^VERSION=//p' "$app/gadia-display"; }
update() { bash "$app/gadia-display" update >"$work/log" 2>&1; }
cat >"$work/published/cosign" <<END
#!/usr/bin/env bash
echo "\$*" >>"$work/checks"
exit "\$(cat "$work/signature")"
END
echo 0 >"$work/signature"
for name in cosign-linux-arm64 cosign-linux-amd64; do cp "$work/published/cosign" "$work/published/$name"; done
publish 0.1.0
update || fail "the update of the sources: $(cat "$work/log")"
[ "$(installed)" = dev ] || fail "a copy of the sources replaced itself"
grep -q '^apt-get upgrade' "$work/calls" || fail "the system is not updated"

sum=$( (sha256sum "$work/published/cosign" 2>/dev/null || shasum -a 256 "$work/published/cosign") | cut -d' ' -f1)
use() {
  sed -e "s/^VERSION=dev$/VERSION=$1/" display/gadia-display >"$work/used"
  bash "$work/used" install --url https://gadia.example.fr --rotate 270 --allow-terminal >/dev/null 2>&1
}
use 0.1.0-rc.7
if update; then fail "a checking tool that is not the known one is used"; fi
[ "$(installed)" = 0.1.0-rc.7 ] || fail "changed without a check"
sed "s/^\(COSIGN_[A-Z0-9]*\)=.*/\1=$sum/" "$app/gadia-display" >"$work/ready"
cp "$work/ready" "$app/gadia-display"
echo 1 >"$work/signature"
if update; then fail "a wrong signature is accepted"; fi
[ "$(installed)" = 0.1.0-rc.7 ] || fail "changed with a wrong signature"
echo 0 >"$work/signature"
update || fail "the update fails: $(cat "$work/log")"
[ "$(installed)" = 0.1.0 ] || fail "not updated"
grep -q 'release.yml@refs/tags/v0.1.0 ' "$work/checks" || fail "the signature is checked for another version"
grep -q '^rotate=270$' "$app/browser" || fail "the update forgets the rotation"
grep -q '^options=(-d -s)$' "$app/start" || fail "the update forgets the terminal"
publish 0.0.9
update
[ "$(installed)" = 0.1.0 ] || fail "an older version is installed"

# A version that does not work here leaves, and is not tried again
cp "$work/ready" "$app/gadia-display"
publish 0.2.0
echo 3 >"$work/restarts"
if update; then fail "a broken version is kept"; fi
[ "$(installed)" = 0.1.0-rc.7 ] || fail "the former version is not back"
: >"$work/downloads"
update || fail "a refused version is an error every night"
[ ! -s "$work/downloads" ] || fail "a refused version is downloaded again"

# The release candidates, only for who asks for them
echo 0 >"$work/restarts"
list() { printf '{"tag_name":"%s","draft":false}\n' "$@" | jq -s . >"$work/releases"; }
publish 0.3.0-rc.10
list v0.3.0-rc.9 v0.3.0-rc.10 v0.2.9 latest
cp "$work/ready" "$app/gadia-display"
update || fail "the update fails: $(cat "$work/log")"
[ "$(installed)" = 0.1.0-rc.7 ] || fail "a release candidate is installed without being asked for"
echo --candidate >>"$app/options"
update || fail "the update fails: $(cat "$work/log")"
[ "$(installed)" = 0.3.0-rc.10 ] || fail "the last release candidate is not installed"
grep -qx -- --candidate "$app/options" || fail "the update forgets the release candidates"
sed "s/^\(COSIGN_[A-Z0-9]*\)=.*/\1=$sum/" "$app/gadia-display" >"$work/ready"
cp "$work/ready" "$app/gadia-display"
publish 0.3.0
list v0.3.0-rc.10 v0.3.0
update || fail "the update fails: $(cat "$work/log")"
[ "$(installed)" = 0.3.0 ] || fail "the final version does not come after its candidates"
echo '{"message":"rate limit"}' >"$work/releases"
update || fail "an answer that is not a list is an error"
[ "$(installed)" = 0.3.0 ] || fail "changed without a list"

display/gadia-display remove >/dev/null
[ ! -e "$app/browser" ] || fail "still there after its removal"
left=$(find "$work/root/etc/systemd/system" -type f)
[ -z "$left" ] || fail "units left: $left"
left=$(find "$work/root/etc" "$work/root/usr" "$app" ! -type d)
[ -z "$left" ] || fail "files left: $left"
grep -qx 'console=serial0,115200 console=tty1 root=PARTUUID=ab-02 rootwait quiet' "$boot/cmdline.txt" ||
  fail "the former start is not back"
echo "OK"
