# shellcheck shell=bash disable=SC2034 # the variables set here are used by the test files
# helpers.sh - shared setup for the tests. Each test file sources it.
# Every test uses a throwaway home folder, fake system tools and a fake router.
# Nothing touches the real network, Keychain or router.

set -u
# CI runners can start processes with SIGPIPE ignored; test under the same
# condition, so a "producer | head" that never ends shows up here too.
trap "" PIPE

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
SCRIPTS="$REPO/skills/network/scripts"
FIX="$REPO/tests/fixtures"
TEST_BASH=${TEST_BASH:-bash}

FAKE=$(mktemp -d "${TMPDIR:-/tmp}/network-test.XXXXXX") || exit 1
FAKE=$(cd "$FAKE" && pwd -P)
H="$FAKE/my home"
SHIMS="$FAKE/shims"
OUT="$FAKE/out"
RT="$FAKE/router"
mkdir -p "$H" "$SHIMS" "$OUT" "$RT" "$FAKE/tmp"
TEST_PATH="$SHIMS:/usr/bin:/bin:/usr/sbin:/sbin"
# The fake router's admin login. The tests check it never leaks anywhere.
PASSWORD='s3cret-PASS-42'
trap 'rm -rf "$FAKE"' EXIT

FAILS=0
PASSES=0
ok() { PASSES=$((PASSES + 1)); printf 'ok    %s\n' "$1"; }
bad() { FAILS=$((FAILS + 1)); printf 'FAIL  %s\n' "$1"; }
check() { _d=$1; shift; if "$@"; then ok "$_d"; else bad "$_d"; fi; }
not() { ! "$@"; }
has_line() { grep -q -- "$1" "${2:-$OUT/last}"; }
fact_is() { [ "$(awk -F'\t' -v k="$1" '$1==k{v=$2} END{print v}' "${3:-$OUT/last}")" = "$2" ]; }

finish() {
  echo
  if [ "$FAILS" = 0 ]; then
    echo "$(basename "$0"): all $PASSES checks passed"
  else
    echo "$(basename "$0"): $FAILS of $((PASSES + FAILS)) checks failed"
    echo "--- last output:"; cat "$OUT/last" 2>/dev/null
    exit 1
  fi
}

sha256() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -d' ' -f1; else sha256sum | cut -d' ' -f1; fi; }

# ------------------------------------------------------------- fake tools
# shim NAME BODY - write an executable fake tool.
shim() { printf '#!/usr/bin/env bash\n%s\n' "$2" > "$SHIMS/$1"; chmod +x "$SHIMS/$1"; }

# Fake router state: copy the fixtures. login_variant picks the login page.
reset_router() {
  rm -rf "$RT"; mkdir -p "$RT"
  cp "$FIX/router/nvram.tsv" "$RT/nvram.tsv"
  echo v2 > "$RT/login_variant"
  : > "$RT/events"; : > "$RT/argv"
  echo 0 > "$RT/cpu_calls"
  echo 02:00:00:00:00:aa > "$RT/arp_mac"
  rm -rf "$H/.config/network-skill/router-pin" "$H/.local/state/network-skill/login-refused"
}

install_router_shims() {
  # curl: a fake ASUS web server. It logs every call's arguments, so the tests
  # can prove the password never appears on a command line.
  cat > "$SHIMS/curl" <<EOF
#!/usr/bin/env bash
RT="$RT"; FIX="$FIX"; PASSWORD='$PASSWORD'
EOF
  cat >> "$SHIMS/curl" <<'EOF'
printf '%s\n' "$*" >> "$RT/argv"
out=""; jar_in=""; jar_out=""; url=""; stdin_body=0; n=0
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out=$2; shift 2 ;;
    -b) jar_in=$2; shift 2 ;;
    -c) jar_out=$2; shift 2 ;;
    -m|-A|-H|-X|-D) shift 2 ;;
    --data|--data-urlencode) n=$((n + 1)); printf '%s\n' "$2" >> "$RT/data.$$"; shift 2 ;;
    --data-binary) [ "$2" = @- ] && stdin_body=1; shift 2 ;;
    http://*|https://*) url=$1; shift ;;
    *) shift ;;
  esac
done
if [ "$stdin_body" = 1 ]; then
  cat > "$RT/stdin.$$"
  tr '&' '\n' < "$RT/stdin.$$" >> "$RT/data.$$"
fi
data() { [ -f "$RT/data.$$" ] && awk -v k="$1" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }' "$RT/data.$$"; }
authed() { [ -n "$jar_in" ] && grep -q 'asus_token' "$jar_in" 2>/dev/null; }
host=${url#*://}; path=/${host#*/}; host=${host%%/*}; host=${host%%:*}
respond() { if [ -n "$out" ]; then cat > "$out"; else cat; fi; }
echo "${path%%\?*} auth=$(authed && echo 1 || echo 0)" >> "$RT/events"
[ -f "$RT/down" ] && { rm -f "$RT/data.$$" "$RT/stdin.$$"; exit 7; }
case "$path" in
  /Main_Login.asp)
    page="$FIX/router/login-$(cat "$RT/login_variant").html"; [ -f "$RT/login-page.html" ] && page="$RT/login-page.html"
    if [ -f "$RT/errnum" ]; then sed "s/\"error_num\": [0-9]*/\"error_num\": $(cat "$RT/errnum")/" "$page" | respond; else respond < "$page"; fi ;;
  /get_Nonce.cgi) echo '{"nonce":"NONCE123"}' | respond ;;
  /login_v2.cgi)
    want=$(printf 'admin:NONCE123:%s:%s' "$PASSWORD" "$(data cnonce)" | { shasum -a 256 2>/dev/null || sha256sum; } | cut -d' ' -f1)
    [ -f "$RT/login_timeout" ] && { rm -f "$RT/data.$$" "$RT/stdin.$$"; exit 28; }
    if [ "$(data login_authorization)" = "$want" ] && [ ! -f "$RT/refuse" ]; then
      printf '%s\tFALSE\t/\tFALSE\t0\tasus_token\tTOKEN123\n' "$host" >> "$jar_out"
      echo "<script>top.location.href='/index.asp';</script>" | respond
    else echo $(( $(cat "$RT/errnum" 2>/dev/null || echo 0) + 1 )) > "$RT/errnum"
      echo "<script>top.location.href='/Main_Login.asp';</script>" | respond; fi ;;
  /login.cgi)
    want=$(printf 'admin:%s' "$PASSWORD" | base64 | tr -d '\n')
    got=$(sed -n 's/^login_authorization=//p' "$RT/stdin.$$" | sed -e 's/%2B/+/g' -e 's#%2F#/#g' -e 's/%3D/=/g')
    if [ "$got" = "$want" ]; then echo '{"asus_token":"TOKEN123"}' | respond
    else echo '{"error_status":"3"}' | respond; fi ;;
  /appGet.cgi*)
    authed || { echo '' | respond; rm -f "$RT/data.$$"; exit 0; }
    hooks=$(printf '%s' "${path#*hook=}" | sed 's/%3B/;/g')
    {
      if printf '%s' "$hooks" | grep -q 'cpu_usage'; then
        c=$(cat "$RT/cpu_calls"); echo $((c + 1)) > "$RT/cpu_calls"
        if [ $((c % 2)) = 0 ]; then cat "$FIX/router/cpu1.json"
        elif [ -f "$RT/cpu_idle" ]; then cat "$FIX/router/cpu2-idle.json"
        else cat "$FIX/router/cpu2.json"; fi
      elif printf '%s' "$hooks" | grep -q 'get_clientlist'; then cat "$FIX/router/clients.json"
      elif printf '%s' "$hooks" | grep -q 'wl_control_channel'; then cat "$FIX/router/chan.json"
      else
        printf '{'
        { printf '%s' "$hooks"; echo; } | tr ';' '\n' | sed -n 's/^nvram_get(\(.*\))$/\1/p' | while read -r k; do
          echo "nvram_get $k" >> "$RT/events"
          awk -F'\t' -v k="$k" '$1==k{v=$2; f=1} END{printf "\"%s\":\"%s\"\n", k, (f ? v : "")}' "$RT/nvram.tsv"
        done | paste -sd, -
        printf '}\n'
      fi
    } | respond ;;
  /Main_LogStatus_Content.asp) authed && respond < "$FIX/router/log.html" ;;
  /applyapp.cgi)
    authed || { echo '' | respond; exit 0; }
    echo "APPLY rc_service=$(data rc_service)" >> "$RT/events"
    while IFS= read -r kv; do
      k=${kv%%=*}; v=${kv#*=}
      case "$k" in action_mode|rc_service) continue ;; esac
      echo "SET $k=$v" >> "$RT/events"
      if [ ! -f "$RT/ignore_apply" ]; then
        awk -F'\t' -v k="$k" -v v="$v" 'BEGIN{OFS="\t"} $1==k{$2=v; f=1} {print} END{if(!f) print k, v}' "$RT/nvram.tsv" > "$RT/nv.new" && mv "$RT/nv.new" "$RT/nvram.tsv"
      fi
    done < "$RT/data.$$"
    echo '{"modify":"1","run_service":"x"}' | respond ;;
  /Logout.asp) echo LOGOUT >> "$RT/events"; echo '' | respond ;;
  *) echo '' | respond ;;
esac
rm -f "$RT/data.$$" "$RT/stdin.$$"
exit 0
EOF
  chmod +x "$SHIMS/curl"
  # security: the macOS Keychain. The item exists only when $RT/keychain exists.
  cat > "$SHIMS/security" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$RT/argv"
[ -f "$RT/keychain" ] || exit 44
case " \$* " in
  *" -w "*) printf '%s\n' '$PASSWORD' ;;
  *) printf 'keychain: "/fake"\nattributes:\n    "acct"<blob>="admin"\n    "mdat"<timedate>=0x3230323631323039  "%s"\n    "svce"<blob>="asus-router"\n' "\$(cat "$RT/keychain")" ;;
esac
EOF
  chmod +x "$SHIMS/security"
  # arp: the router's hardware address, as macOS prints it (no leading zeros).
  cat > "$SHIMS/arp" <<EOF
#!/usr/bin/env bash
m=\$(sed 's/:0\([0-9a-f]\)/:\1/g; s/^0\([0-9a-f]\)/\1/' "$RT/arp_mac")
for a in "\$@"; do h=\$a; done
echo "? (\$h) at \$m on en0 ifscope [ethernet]"
EOF
  chmod +x "$SHIMS/arp"
}

# Fake Mac tools. Their output comes from files in $FAKE/mac, chosen per test.
install_mac_shims() {
  mkdir -p "$FAKE/mac"
  cp "$FIX/airport-good.txt" "$FAKE/mac/airport"
  cp "$FIX/ping-mac.txt" "$FAKE/mac/ping.router"
  cp "$FIX/ping-mac.txt" "$FAKE/mac/ping.internet"
  cp "$FIX/dig-ok.txt" "$FAKE/mac/dig"
  cp "$FIX/nq-v.txt" "$FAKE/mac/nq"
  : > "$FAKE/mac/nq.calls"
  shim system_profiler "cat '$FAKE/mac/airport'"
  shim ping "for a in \"\$@\"; do h=\$a; done; case \$h in 1.1.1.1|8.8.8.8) cat '$FAKE/mac/ping.internet' ;; *) cat '$FAKE/mac/ping.router' ;; esac"
  shim dig "cat '$FAKE/mac/dig'"
  shim netstat "cat '$FIX/netstat.txt'"
  shim route "printf '   route to: default\n    gateway: 192.168.1.1\n  interface: en0\n'"
  shim ip "exit 1"
  shim networksetup "printf 'Hardware Port: Wi-Fi\nDevice: en0\nEthernet Address: 02:00:00:00:00:01\n'"
  shim scutil "case \"\$1\" in --proxy) printf '<dictionary> {\n  HTTPEnable : 0\n}\n' ;; --nc) [ -f '$FAKE/mac/vpn' ] && echo '* (Connected)   ABC brand  \"Work VPN\"  [VPN/com.example]' ;; esac; exit 0"
  shim ifconfig "printf 'en0: flags=8863<UP> mtu 1500\n\tinet 192.168.1.50 netmask 0xffffff00\nutun0: flags=8051<UP> mtu 1380\n\tinet6 fe80::1%%utun0 prefixlen 64\n'"
  shim nettop "cat '$FIX/nettop.txt'"
  shim networkQuality "echo call >> '$FAKE/mac/nq.calls'; cat '$FAKE/mac/nq'"
  shim sudo "exit 1"
  shim wdutil "exit 1"
}

# run_net ARGS... - run network.sh against the fake home. Output to $OUT/last.
run_net() {
  env HOME="$H" TMPDIR="$FAKE/tmp" PATH="$TEST_PATH" NETWORK_SKILL_OS=Darwin NETWORK_SKILL_TEST=1 \
    ROUTER_WAIT=10 ROUTER_SETTLE=0 ROUTER_DROP_WAIT=0 ROUTER_SAMPLE="${ROUTER_SAMPLE_TEST:-0}" NETWORK_SKILL_NOW="2026 12 09 13 00 00" \
    XDG_CONFIG_HOME= XDG_STATE_HOME= \
    "$TEST_BASH" "$SCRIPTS/network.sh" "$@" > "$OUT/last" 2>"$OUT/last.err"
}
run_router() {
  env HOME="$H" TMPDIR="$FAKE/tmp" PATH="$TEST_PATH" NETWORK_SKILL_OS=Darwin ROUTER_URL="${URL_OVERRIDE:-http://192.168.1.1}" \
    ROUTER_WAIT=10 ROUTER_SETTLE=0 ROUTER_DROP_WAIT=0 ROUTER_SAMPLE="${ROUTER_SAMPLE_TEST:-0}" NETWORK_SKILL_NOW="2026 12 09 13 00 00" \
    XDG_CONFIG_HOME= XDG_STATE_HOME= \
    "$TEST_BASH" "$SCRIPTS/router.sh" "$@" > "$OUT/last" 2>"$OUT/last.err"
}

# no_leak - true when the password appears in no log, output or saved file.
no_leak() { ! grep -rqF -- "$PASSWORD" "$RT" "$OUT" "$H" "$FAKE/tmp" 2>/dev/null; }
