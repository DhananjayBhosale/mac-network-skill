#!/usr/bin/env bash
# router.sh - talk to an ASUS router (stock Asuswrt or Asuswrt-Merlin) through
# its web API. Used by network.sh; it can also run on its own.
#
# Usage: router.sh probe                 reachability, model and login type; no login
#        router.sh survey                log in, read settings and status, log out
#        router.sh read KEY...           log in, print the current value of each setting
#        router.sh apply PLAN BACKUP --yes [--allow-security]
#                                        back up the current values, then change the
#                                        settings in PLAN; refuses if a current value
#                                        differs from the one the owner was shown
#
# PLAN lines: "set<TAB>key<TAB>expected-old<TAB>new" and "svc<TAB>service".
# Only the keys and services in WRITE_KEYS and WRITE_SERVICES can be written.
# Wi-Fi names and passwords, admin access, port forwarding and firmware are not
# on those lists. AiProtection switches also need --allow-security.
#
# The login is read from the macOS Keychain (service "asus-router", account = the
# admin username). It is never printed, written to a file or put on a command
# line. It is sent only to a private address that shows an ASUS login page, and
# after the first good login only to the same router (address and hardware
# address are pinned in ~/.config/network-skill/router-pin).
# Settings: ROUTER_URL (default http://<default gateway>), ROUTER_USER.

set -u
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"
# shellcheck source=parse.sh
. "$SCRIPT_DIR/parse.sh"

KEYCHAIN_SERVICE=asus-router
WRITE_KEYS=" bwdpi_db_enable qos_enable qos_type qos_obw qos_ibw acs_dfs wl1_bw_160 wl0_chanspec wl1_chanspec wl0_bw wan0_dnsenable_x wan0_dns1_x wan0_dns2_x wrs_protect_enable wrs_mals_enable wrs_vp_enable wrs_cc_enable "
SECURITY_KEYS=" wrs_protect_enable wrs_mals_enable wrs_vp_enable wrs_cc_enable "
WRITE_SERVICES=" restart_wireless restart_qos restart_firewall restart_wrs restart_wan_if_0 reboot "
# Settings read by "survey". Nothing secret: no Wi-Fi keys, no passwords.
READ_KEYS="productid odmpid firmver buildno extendno webs_state_flag webs_state_info
 wan0_state_t wan0_sbstate_t wan0_auxstate_t link_internet wan0_proto wan0_dnsenable_x wan0_dns wan0_dns1_x wan0_dns2_x
 qos_enable qos_type qos_obw qos_ibw TM_EULA
 wrs_protect_enable wrs_mals_enable wrs_vp_enable wrs_cc_enable bwdpi_db_enable bwdpi_wh_enable
 smart_connect_x acs_dfs
 wl0_nband wl1_nband
 wl0_chanspec wl0_bw wl0_txpower wl0_ofdma wl0_mumimo wl0_atf wl0_user_rssi wl0_11ax wl0_radio
 wl1_chanspec wl1_bw wl1_bw_160 wl1_txpower wl1_ofdma wl1_mumimo wl1_atf wl1_user_rssi wl1_11ax wl1_radio"

UA_WEB="Mozilla/5.0 (Macintosh) network-skill/$NETWORK_SKILL_VERSION"
UA_APP="asusrouter-Android-DUTUtil-1.0.0.245"

W=$(mktemp -d "${TMPDIR:-/tmp}/network-router.XXXXXX") || exit 1
chmod 700 "$W"
JAR="$W/cookies"
: > "$JAR"; chmod 600 "$JAR"
LOGGED_IN=0
cleanup() {
  [ "$LOGGED_IN" = 1 ] && logout
  rm -rf "$W"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

default_url() {
  _gw=""
  if [ "$IS_MAC" = 1 ]; then _gw=$(route -n get default 2>/dev/null | awk '/gateway:/{print $2; exit}')
  else _gw=$(ip route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "via") {print $(i+1); exit}}'); fi
  [ -n "$_gw" ] && printf 'http://%s' "$_gw"
}

set_paths; load_config
URL=${ROUTER_URL:-$(default_url)}
URL=${URL%/}
case "$URL" in
  http://?*|https://?*) ;;
  '') echo "router.sh: no router address; set ROUTER_URL" >&2; exit 2 ;;
  *) URL="http://$URL" ;;
esac
# Only scheme://host[:port]: no user part ("a@b" sends to b), no path.
printf '%s' "$URL" | grep -Eq '^https?://[A-Za-z0-9.-]+(:[0-9]{1,5})?$' ||
  { echo "router.sh: ROUTER_URL must look like http://192.168.50.1 or http://192.168.50.1:8080" >&2; exit 2; }
HOSTPART=${URL#*://}; HOSTPART=${HOSTPART%%:*}
# A router's HTTPS certificate is self-signed, so it cannot be checked.
INSECURE=""; case "$URL" in https://*) INSECURE=1 ;; esac
PIN_FILE="$CONFIG_DIR/router-pin"
REFUSED_FILE="$STATE_DIR/login-refused"

rcurl() {
  # -q (first) skips ~/.curlrc; --noproxy keeps the login off any proxy.
  curl -q --noproxy '*' -s -m "${ROUTER_TIMEOUT:-12}" ${INSECURE:+-k} -A "${UA:-$UA_WEB}" -H "Referer: $URL/index.asp" \
    -b "$JAR" -c "$JAR" "$@"
}

# rand N - N random letters and digits. The input is bounded: with SIGPIPE ignored
# (as on some CI runners), "tr < /dev/urandom | head" would never end.
rand() {
  _r=""
  while [ "${#_r}" -lt "$1" ]; do
    _r="$_r$(head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9')"
  done
  printf '%s' "$_r" | cut -c "1-$1"
}
sha256_hex() {
  if have shasum; then shasum -a 256 | awk '{print $1}'
  elif have sha256sum; then sha256sum | awk '{print $1}'
  else openssl dgst -sha256 -r | awk '{print $1}'; fi
}
# Stock firmware names the session cookie asus_token; over HTTPS some use asus_s_token.
has_token() { grep -Eq '(^|[[:space:]])asus_s?_?token[[:space:]]' "$JAR" 2>/dev/null; }
US=$(printf '\037')
# valid_name / valid_value - the only setting names and values apply accepts.
valid_name() { [ -n "$1" ] && [ "${#1}" -le 40 ] && case "$1" in *[!a-z0-9_]*) false ;; *) true ;; esac; }
valid_value() { [ "${#1}" -le 64 ] && case "$1" in *[!A-Za-z0-9./:_-]*) false ;; *) true ;; esac; }
pin_get() { [ -f "$PIN_FILE" ] && sed -n "s/^$1=//p" "$PIN_FILE" | head -1; }

# private_host HOST - true for a private IPv4 address (10/8, 172.16/12, 192.168/16).
private_host() {
  printf '%s' "$1" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || return 1
  case "$1" in
    10.*|192.168.*) return 0 ;;
    172.*) _o=${1#172.}; _o=${_o%%.*}; [ "$_o" -ge 16 ] && [ "$_o" -le 31 ] ;;
    *) return 1 ;;
  esac
}
# hw_addr HOST - the hardware (MAC) address the system has for HOST, lower case,
# two digits per part. Empty when unknown.
hw_addr() {
  if [ "$IS_MAC" = 1 ]; then _m=$(arp -n "$1" 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "at") {print $(i+1); exit}}')
  else _m=$(ip neigh show "$1" 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "lladdr") {print $(i+1); exit}}'); fi
  printf '%s' "$_m" | awk -F: 'NF == 6 { for (i = 1; i <= 6; i++) { p = tolower($i); if (p !~ /^[0-9a-f][0-9a-f]?$/) exit; printf "%s%s", (i > 1 ? ":" : ""), (length(p) == 1 ? "0" p : p) } }'
}

# ------------------------------------------------------------------ probe
# probe_router - fills P_REACH, P_MODEL, P_LOGIN (v2|legacy|unknown), P_ASUS, P_LOCKED, P_CAPTCHA.
probe_router() {
  P_REACH=0; P_MODEL=""; P_LOGIN=unknown; P_ASUS=0; P_LOCKED=0; P_CAPTCHA=0; P_ERRS=""
  rcurl -o "$W/login.html" "$URL/Main_Login.asp" || return 1
  [ -s "$W/login.html" ] || return 1
  P_REACH=1
  P_MODEL=$(sed -n 's/.*class="prod_madelName">\([^<]*\)<.*/\1/p' "$W/login.html" | head -1)
  grep -q 'prod_madelName\|<title>ASUS Login</title>' "$W/login.html" && P_ASUS=1
  if grep -q 'login_v2.cgi' "$W/login.html"; then P_LOGIN=v2
  elif grep -q 'login.cgi' "$W/login.html"; then P_LOGIN=legacy; fi
  _info=$(sed -n "s/.*login_info *= *tryParseJSON('\(.*\)');.*/\1/p" "$W/login.html" | head -1)
  _lock=$(printf '%s' "$_info" | sed -n 's/.*"lock_time": *\(-\{0,1\}[0-9]*\).*/\1/p')
  _errs=$(printf '%s' "$_info" | sed -n 's/.*"error_num": *\([0-9]*\).*/\1/p')
  P_ERRS=$_errs
  is_uint "${_lock:-x}" && [ "$_lock" -gt 0 ] && P_LOCKED=1
  if is_uint "${_errs:-x}" && [ "$_errs" -ge 2 ] && grep -q '"captcha": *[1-9]' "$W/login.html"; then P_CAPTCHA=1; fi
  return 0
}

# ------------------------------------------------------------------ login
keychain_user() {
  [ -n "${ROUTER_USER:-}" ] && { printf '%s' "$ROUTER_USER"; return 0; }
  have security || return 1
  security find-generic-password -s "$KEYCHAIN_SERVICE" 2>/dev/null |
    sed -n 's/^ *"acct"<blob>="\(.*\)"$/\1/p' | head -1
}
# keychain_stamp - the Keychain item's last-change time; a refused login is not
# tried again until it changes.
keychain_stamp() {
  have security || { echo none; return 0; }
  security find-generic-password -s "$KEYCHAIN_SERVICE" 2>/dev/null | grep '"mdat"' | head -1
}
# keychain_password USER - print the password to stdout (captured by the caller only).
keychain_password() {
  if have security; then security find-generic-password -s "$KEYCHAIN_SERVICE" -a "$1" -w 2>/dev/null; return; fi
  if have secret-tool; then secret-tool lookup service "$KEYCHAIN_SERVICE" account "$1" 2>/dev/null; return; fi
  return 1
}

# login - sets LOGIN_STATUS: ok, no_credentials, unreachable, locked, captcha,
# refused (now or before), not_private, not_asus, other_router, no_hwaddr, error.
# It never tries again after a refused password: two failures turn on the
# router's captcha, and more lock the admin page.
login() {
  LOGIN_STATUS=error
  probe_router || { LOGIN_STATUS=unreachable; return 1; }
  private_host "$HOSTPART" || { LOGIN_STATUS=not_private; return 1; }
  [ "$P_ASUS" = 1 ] || { LOGIN_STATUS=not_asus; return 1; }
  [ "$P_LOCKED" = 1 ] && { LOGIN_STATUS=locked; return 1; }
  [ "$P_CAPTCHA" = 1 ] && { LOGIN_STATUS=captcha; return 1; }
  _mac=$(hw_addr "$HOSTPART")
  # Without a hardware address the router cannot be told apart from another one.
  [ -n "$_mac" ] || { LOGIN_STATUS=no_hwaddr; return 1; }
  if [ -f "$PIN_FILE" ]; then
    if [ "$(pin_get url)" != "$URL" ] || { [ -n "$(pin_get mac)" ] && [ "$(pin_get mac)" != "$_mac" ]; } ||
       { [ "$(pin_get login)" = v2 ] && [ "$P_LOGIN" != v2 ]; }; then
      LOGIN_STATUS=other_router; return 1
    fi
  fi
  _user=$(keychain_user) || _user=""
  [ -n "$_user" ] || { LOGIN_STATUS=no_credentials; return 1; }
  _stamp=$(keychain_stamp)
  if [ -f "$REFUSED_FILE" ] && [ "$(cat "$REFUSED_FILE")" = "$_stamp" ]; then LOGIN_STATUS=refused; return 1; fi
  _pw=$(keychain_password "$_user") || _pw=""
  [ -n "$_pw" ] || { LOGIN_STATUS=no_credentials; return 1; }
  _tried=0
  if [ "$P_LOGIN" = v2 ]; then
    _id=$(rand 10)
    _nonce=$(rcurl -X POST -H 'Content-Type: application/json' --data "{\"id\":\"$_id\"}" "$URL/get_Nonce.cgi" |
      sed -n 's/.*"nonce" *: *"\([^"]*\)".*/\1/p')
    if [ -n "$_nonce" ]; then
      _cnonce=$(rand 32)
      # printf is a shell builtin, so the password never appears in a process list.
      _auth=$({ printf '%s:%s:' "$_user" "$_nonce"; printf '%s' "$_pw"; printf ':%s' "$_cnonce"; } | sha256_hex)
      printf 'group_id=&action_mode=&action_script=&action_wait=5&current_page=Main_Login.asp&next_page=index.asp&login_authorization=%s&id=%s&cnonce=%s&login_captcha=' \
        "$_auth" "$_id" "$_cnonce" | rcurl -o "$W/login.out" --data-binary @- "$URL/login_v2.cgi" && _tried=1
    fi
  elif [ "$P_LOGIN" = legacy ]; then
    # Older firmware: base64 of "user:password", sent through stdin, URL-encoded.
    { printf 'login_authorization='; { printf '%s:' "$_user"; printf '%s' "$_pw"; } | base64 | tr -d '\n' |
        sed -e 's/+/%2B/g' -e 's#/#%2F#g' -e 's/=/%3D/g'; } |
      UA=$UA_APP rcurl -o "$W/login.out" --data-binary @- "$URL/login.cgi" && _tried=1
    _tok=$(sed -n 's/.*"asus_token" *: *"\([^"]*\)".*/\1/p' "$W/login.out" 2>/dev/null)
    if [ -n "$_tok" ] && ! has_token; then
      printf '%s\tFALSE\t/\tFALSE\t0\tasus_token\t%s\n' "$HOSTPART" "$_tok" >> "$JAR"
    fi
  fi
  _pw=""; _auth=""; unset _pw _auth
  [ "$_tried" = 1 ] || { LOGIN_STATUS=error; return 1; }
  if has_token && appget "nvram_get(firmver)" "$W/hello.json" && grep -q firmver "$W/hello.json"; then
    LOGIN_STATUS=ok; LOGGED_IN=1
    rm -f "$REFUSED_FILE"
    if [ ! -f "$PIN_FILE" ]; then
      mkdir -p "$CONFIG_DIR" && chmod 700 "$CONFIG_DIR"
      { echo "# The router this skill may send the login to. Delete this file after replacing the router."
        echo "url=$URL"; echo "mac=$_mac"; echo "login=$P_LOGIN"; echo "model=$P_MODEL"; } > "$PIN_FILE"
      chmod 600 "$PIN_FILE"
      PINNED_NOW=$_mac
    fi
    return 0
  fi
  if has_token; then LOGIN_STATUS=error; LOGGED_IN=1; return 1; fi
  # Only the router's own "wrong user or password" answer (error_status 3) counts
  # as refused. A timeout or any other answer is an error and may be tried again.
  _es=$(tr -d '\n' < "$W/login.out" 2>/dev/null | sed -n 's/.*error_status[^0-9]*\([0-9][0-9]*\).*/\1/p')
  if [ -z "$_es" ]; then
    # login_v2 answers with a redirect; the login page then counts the failure.
    _before=$P_ERRS
    if probe_router && is_uint "${_before:-x}" && is_uint "${P_ERRS:-x}" && [ "$P_ERRS" -gt "$_before" ]; then _es=3; fi
  fi
  case "$_es" in
    3) LOGIN_STATUS=refused
       mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR" && printf '%s\n' "$_stamp" > "$REFUSED_FILE" ;;
    7|8) LOGIN_STATUS=locked ;;
    10) LOGIN_STATUS=captcha ;;
    *) LOGIN_STATUS=error ;;
  esac
  return 1
}

logout() {
  rcurl -o /dev/null "$URL/Logout.asp" 2>/dev/null
  LOGGED_IN=0
}

# appget HOOKS OUTFILE - one read through appGet.cgi. HOOKS are joined with ";".
appget() { rcurl -o "$2" "$URL/appGet.cgi?hook=$(printf '%s' "$1" | sed 's/;/%3B/g')"; }

# nvram_read KEY... - print "key<TAB>value" for each key, in groups of 15.
nvram_read() {
  _i=0; _hooks=""
  for _k in "$@" ''; do
    if [ -n "$_k" ]; then _hooks="$_hooks${_hooks:+;}nvram_get($_k)"; _i=$((_i + 1)); fi
    if { [ "$_i" -ge 15 ] || [ -z "$_k" ]; } && [ -n "$_hooks" ]; then
      appget "$_hooks" "$W/nv.json" && json_flatten "$W/nv.json"
      _i=0; _hooks=""
    fi
  done
}

# ----------------------------------------------------------------- survey
survey() {
  FACTS="$W/facts"; : > "$FACTS"
  if ! login; then
    fact router.reachable "$P_REACH"
    [ -n "${P_MODEL:-}" ] && fact router.model "$P_MODEL"
    fact router.login "$LOGIN_STATUS"
    fact router.login_type "${P_LOGIN:-unknown}"
    cat "$FACTS"; return 0
  fi
  fact router.reachable 1
  fact router.login ok
  [ -n "${PINNED_NOW:-}" ] && fact router.pinned_now "$PINNED_NOW"
  fact router.login_type "$P_LOGIN"

  # shellcheck disable=SC2086 # READ_KEYS is a word list on purpose
  nvram_read $READ_KEYS > "$W/nv.tsv"
  nv() { get "$1" "$W/nv.tsv"; }
  _model=$(nv odmpid); [ -n "$_model" ] || _model=$(nv productid); [ -n "$_model" ] || _model=$P_MODEL
  fact router.model "$_model"
  _fv=$(nv firmver); _bn=$(nv buildno); _ex=$(nv extendno)
  fact router.fw "$_fv.${_bn}${_ex:+_$_ex}"
  # Merlin numbers builds like "388.8" (with a dot); stock firmware like "102" or "388".
  case "$_bn" in
    *.*) fact router.fw_kind merlin ;;
    *[!0-9_]*|'') fact router.fw_kind unknown ;;
    *) fact router.fw_kind stock ;;
  esac
  case "$(nv webs_state_flag)" in
    1|2) fact router.fw_update 1; fact router.fw_update_version "$(nv webs_state_info)" ;;
    0) fact router.fw_update 0 ;;
  esac
  # Every setting is stored as router.nv.<key>.
  awk -F'\t' '$1 != "" {print "router.nv." $0}' "$W/nv.tsv" >> "$FACTS"

  # CPU and internet load: two samples three seconds apart.
  appget "cpu_usage(appobj);netdev(appobj);memory_usage(appobj);uptime()" "$W/s1.json"
  _t1=$(date +%s); sleep "${ROUTER_SAMPLE:-3}"
  appget "cpu_usage(appobj);netdev(appobj)" "$W/s2.json"
  _t2=$(date +%s)
  load_facts "$W/s1.json" "$W/s2.json" $((_t2 - _t1)) >> "$FACTS"

  case "${NETWORK_SKILL_JSON:-auto}" in plain) fact router.json_plain 1 ;; auto) have jq || have python3 || fact router.json_plain 1 ;; esac
  appget "get_clientlist(appobj)" "$W/clients.json"
  json_flatten "$W/clients.json" 2>/dev/null | client_facts >> "$FACTS"

  appget "wl_control_channel(appobj)" "$W/chan.json"
  chan_facts "$W/chan.json" | awk -F'\t' '{ print "router.wl" $1 ".channel\t" $2 }' >> "$FACTS"

  if rcurl -o "$W/log.html" "$URL/Main_LogStatus_Content.asp" && [ -s "$W/log.html" ]; then
    _up=$(get router.uptime_s)
    html_textarea < "$W/log.html" |
      parse_syslog "${NETWORK_SKILL_NOW:-$(date '+%Y %m %d %H %M %S')}" "${_up:-}" "$STATE_DIR/applies.log" >> "$FACTS"
  fi
  logout
  # ROUTER_CAPTURE_DIR: keep the raw load and channel answers, to build fixtures from.
  # Never the cookies, the login answer, the client list or the log. Never commit them.
  if [ -n "${ROUTER_CAPTURE_DIR:-}" ] && mkdir -p "$ROUTER_CAPTURE_DIR"; then
    chmod 700 "$ROUTER_CAPTURE_DIR"
    for _f in s1.json s2.json chan.json; do [ -f "$W/$_f" ] && cp "$W/$_f" "$ROUTER_CAPTURE_DIR/$_f"; done
  fi
  cat "$FACTS"
}

# load_facts SAMPLE1 SAMPLE2 SECONDS - CPU, memory, uptime and internet throughput
# from two raw appGet answers. The router's answer is not valid JSON
# ("cpu_usage":{{...}}, a JavaScript "netdev = {...}" block, unquoted keys), so it
# is read as text, without a JSON reader.
load_facts() {
  awk -v secs="$3" '
  function hex(s,   i, c, v) { v = 0; s = tolower(s); sub(/^0x/, "", s)
    for (i = 1; i <= length(s); i++) { c = index("0123456789abcdef", substr(s, i, 1)); if (!c) return -1; v = v * 16 + c - 1 }
    return v }
  # num(text, label) - the number after "label":"  (or label:) in text.
  function num(t, l,   i) { i = index(t, l); if (!i) return ""; t = substr(t, i + length(l)); sub(/^"?[ :]*"?/, "", t)
    if (!match(t, /^(0x)?[0-9A-Fa-f]+/)) return ""; return substr(t, 1, RLENGTH) }
  FNR == 1 { f++ }
  { txt[f] = txt[f] $0 }
  END {
    for (f = 1; f <= 2; f++) {
      t = txt[f]
      # cpuN:{"total":"…","usage":"…"}
      while (match(t, /"cpu[0-9]+": *\{[^}]*\}/)) {
        m = substr(t, RSTART, RLENGTH); t = substr(t, RSTART + RLENGTH)
        id = m; sub(/^"/, "", id); sub(/".*/, "", id)
        ct[f, id] = num(m, "\"total\"") + 0; cu[f, id] = num(m, "\"usage\"") + 0
        if (f == 1) cpus[id] = 1
      }
      t = txt[f]
      if (match(t, /.INTERNET.: *\{[^}]*\}/)) { m = substr(t, RSTART, RLENGTH); rx[f] = hex(num(m, "rx")); tx[f] = hex(num(m, "tx")) }
    }
    t = txt[1]
    if (match(t, /"memory_usage": *\{+[^}]*\}/)) { m = substr(t, RSTART, RLENGTH); mt = num(m, "\"total\"") + 0; mf = num(m, "\"free\"") + 0; mu = num(m, "\"used\"") + 0 }
    if (match(t, /[0-9]+ secs since boot/)) { up = substr(t, RSTART, RLENGTH); sub(/ .*/, "", up) }
    worst = -1; sum = 0; cores = 0
    for (id in cpus) {
      dt = ct[2, id] - ct[1, id]; du = cu[2, id] - cu[1, id]
      if (dt > 0 && du >= 0) { p = du * 100 / dt; sum += p; cores++; if (p > worst) worst = p } }
    if (cores > 0) { printf "router.cpu_pct\t%.0f\n", sum / cores; printf "router.cpu_max_pct\t%.0f\n", worst }
    if (mt > 0) { if (mu == 0 && mf > 0) mu = mt - mf; printf "router.mem_pct\t%.0f\n", mu * 100 / mt }
    if (up != "") print "router.uptime_s\t" up
    if (secs > 0) {
      if ((1 in rx) && (2 in rx) && rx[1] >= 0 && rx[2] >= rx[1]) printf "router.wan.rx_mbps\t%.1f\n", (rx[2] - rx[1]) * 8 / secs / 1000000
      if ((1 in tx) && (2 in tx) && tx[1] >= 0 && tx[2] >= tx[1]) printf "router.wan.tx_mbps\t%.1f\n", (tx[2] - tx[1]) * 8 / secs / 1000000
    }
  }' "$1" "$2"
}

# chan_facts FILE - "band<TAB>channel" for each radio, from the raw
# wl_control_channel answer ({["6", "149"]}, also not valid JSON).
chan_facts() {
  awk '{ t = t $0 } END { if (!match(t, /\[[^]]*\]/)) exit
    n = split(substr(t, RSTART + 1, RLENGTH - 2), a, ",")
    for (i = 1; i <= n; i++) { v = a[i]; gsub(/[^0-9]/, "", v); if (v != "") print (i - 1) "\t" v } }' "$1"
}

# client_facts - flattened get_clientlist -> counts per band, and the online
# wireless clients with a weak signal (name, band, signal, link rate).
client_facts() {
  awk -F'\t' '
  function is_mac(s,   p, i, n) { n = split(s, p, ":"); if (n != 6) return 0
    for (i = 1; i <= 6; i++) if (p[i] !~ /^[0-9A-Fa-f][0-9A-Fa-f]$/) return 0
    return 1 }
  { n = split($1, p, ".") }
  n == 3 && p[1] == "get_clientlist" && is_mac(p[2]) { m = p[2]; seen[m] = 1; val[m, p[3]] = $2 }
  END {
    for (m in seen) {
      if (val[m, "isOnline"] != "1") continue
      total++; wl = val[m, "isWL"]; band = (wl == "0" || wl == "") ? "wired" : (wl == "1" ? "2.4" : "5")
      cnt[band]++
      if (band == "wired") continue
      r = val[m, "rssi"] + 0; rate = val[m, "curTx"] + 0
      nm = val[m, "nickName"]; if (nm == "") nm = val[m, "name"]; if (nm == "") nm = val[m, "vendor"]; if (nm == "") nm = "unnamed device"
      gsub(/[|\t]/, " ", nm)
      if (r < 0 && r <= -72) { weak++
        if (weak <= 10) print "router.client.weak." weak "\t" nm "|" band "|" r "|" rate }
    }
    print "router.clients.total\t" total + 0
    print "router.clients.wired\t" cnt["wired"] + 0
    print "router.clients.2g\t" cnt["2.4"] + 0
    print "router.clients.5g\t" cnt["5"] + 0
    print "router.clients.weak\t" weak + 0
  }'
}

# ------------------------------------------------------------------ apply
reachable_again() { appget "nvram_get(firmver)" "$W/ping.json" 2>/dev/null && grep -q firmver "$W/ping.json"; }

# wait_for_router SERVICES - wait for the change to take effect.
wait_for_router() {
  case "$1" in
    *restart_wireless*)
      # The Wi-Fi goes down (this computer too) and comes back.
      _t=0
      while [ "$_t" -lt "${ROUTER_DROP_WAIT:-30}" ] && reachable_again; do sleep 2; _t=$((_t + 2)); done ;;
    *) sleep "${ROUTER_SETTLE:-5}" ;;
  esac
  _t=0
  while [ "$_t" -lt "${ROUTER_WAIT:-150}" ]; do
    reachable_again && break
    sleep 5; _t=$((_t + 5))
  done
  # The session can end with the restart. Log in again once.
  if ! reachable_again; then
    : > "$JAR"; LOGGED_IN=0
    login >/dev/null 2>&1 || return 1
  fi
  case "$1" in
    *restart_wan_if*)
      _t=0
      while [ "$_t" -lt "${ROUTER_WAIT:-150}" ]; do
        [ "$(nvram_read link_internet | awk -F'\t' '{print $2}')" = 2 ] && break
        sleep 5; _t=$((_t + 5))
      done ;;
  esac
  return 0
}

# write_backup FILE OLD.TSV SERVICES MODEL FIRMWARE - a key<TAB>value file that bash
# can always read back, and a JSON copy beside it. Fails unless the file reads
# back exactly.
write_backup() {
  _b=$1; _tsv=${_b%.json}.tsv
  mkdir -p "$(dirname "$_b")" && chmod 700 "$(dirname "$_b")" || return 1
  {
    printf '#created\t%s\n#router\t%s\n#model\t%s\n#firmware\t%s\n#services\t%s\n#fixes\t%s\n' \
      "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$URL" "$4" "$5" "$3" "${NETWORK_FIXES:-}"
    cat "$2"
  } > "$_tsv.tmp" && chmod 600 "$_tsv.tmp" || return 1
  # Read it back the way rollback will; refuse if anything differs.
  grep -v '^#' "$_tsv.tmp" > "$W/bvals"
  cmp -s "$W/bvals" "$2" || return 1
  {
    printf '{"schema":1,"created":%s,"router":%s,"model":%s,"firmware":%s,"services":%s,"fixes":%s,"values":' \
      "$(json_str "$(awk -F'\t' '$1 == "#created" {print $2}' "$_tsv.tmp")")" "$(json_str "$URL")" "$(json_str "$4")" \
      "$(json_str "$5")" "$(json_str "$3")" "$(json_str "${NETWORK_FIXES:-}")"
    json_object "$W/bvals"
    printf '}\n'
  } > "$_b.tmp" && chmod 600 "$_b.tmp" || return 1
  mv "$_tsv.tmp" "$_tsv" && mv "$_b.tmp" "$_b"
}

# apply_plan PLAN BACKUP SECURITY - change settings. Writes BACKUP first and stops if
# it cannot, or if a current value is not the one the owner was shown.
apply_plan() {
  _plan=$1; _backup=$2; _sec=$3
  _keys=""; _svcs=""
  : > "$W/plan.ok"
  # Tabs become \037 so that read keeps empty fields (a tab IFS would merge them).
  tr '\t' '\037' < "$_plan" > "$W/plan.us"
  while IFS="$US" read -r _kind _a _b _c; do
    case "$_kind" in
      set)
        valid_name "$_a" || { echo "REFUSED: bad setting name" >&2; return 2; }
        case "$WRITE_KEYS" in *" $_a "*) ;; *) echo "REFUSED: $_a is not a setting this skill may change" >&2; return 2 ;; esac
        case "$SECURITY_KEYS" in *" $_a "*) [ "$_sec" = 1 ] || { echo "REFUSED: $_a is a security switch; it needs --allow-security" >&2; return 2; } ;; esac
        valid_value "$_c" || { echo "REFUSED: unexpected value for $_a" >&2; return 2; }
        case "$_b" in '?') ;; *) valid_value "$_b" || { echo "REFUSED: unexpected old value for $_a" >&2; return 2; } ;; esac
        _keys="$_keys $_a"; printf 'set\t%s\t%s\t%s\n' "$_a" "$_b" "$_c" >> "$W/plan.ok" ;;
      svc)
        case "$WRITE_SERVICES" in *" $_a "*) ;; *) echo "REFUSED: service $_a is not allowed" >&2; return 2 ;; esac
        _svcs="$_svcs${_svcs:+;}$(printf '%s' "$_a" | sed 's/^restart_wan_if_0$/restart_wan_if 0/')" ;;
      ''|'#'*) ;;
      *) echo "REFUSED: unknown plan line" >&2; return 2 ;;
    esac
  done < "$W/plan.us"
  [ -n "$_keys" ] || [ "$_svcs" = reboot ] || { echo "REFUSED: nothing to change" >&2; return 2; }
  case ";$_svcs;" in *";reboot;"*) [ "$_svcs" = reboot ] && [ -z "$_keys" ] || { echo "REFUSED: a restart is applied on its own" >&2; return 2; } ;; esac
  tr '\t' '\037' < "$W/plan.ok" > "$W/plan.okus"

  login || { echo "LOGIN $LOGIN_STATUS" >&2; return 3; }
  : > "$W/old.tsv"
  # shellcheck disable=SC2086 # word list on purpose
  [ -n "$_keys" ] && nvram_read $_keys > "$W/old.tsv"
  while IFS="$US" read -r _kind _a _b _c; do
    grep -q "^$_a$TAB" "$W/old.tsv" || { echo "REFUSED: could not read the current value of $_a, so no backup" >&2; return 4; }
    _now=$(get "$_a" "$W/old.tsv")
    if [ "$_b" != "?" ] && [ "$_now" != "$_b" ]; then
      echo "REFUSED: $_a is now \"$_now\", not \"$_b\" as shown in the dry run. Nothing changed; run the dry run again." >&2
      return 6
    fi
  done < "$W/plan.okus"
  nvram_read odmpid productid firmver buildno extendno > "$W/id.tsv"
  _m=$(get odmpid "$W/id.tsv"); [ -n "$_m" ] || _m=$(get productid "$W/id.tsv")
  if [ -n "${EXPECT_MODEL:-}" ] && [ "$_m" != "$EXPECT_MODEL" ]; then
    echo "REFUSED: this router is \"$_m\", the backup is from \"$EXPECT_MODEL\"" >&2; return 6
  fi
  _fw="$(get firmver "$W/id.tsv").$(get buildno "$W/id.tsv")"; _ex=$(get extendno "$W/id.tsv"); _fw="$_fw${_ex:+_$_ex}"
  if [ "$_svcs" = reboot ] && [ -z "$_keys" ]; then
    # A restart changes no setting, so there is nothing to back up or undo.
    printf 'action_mode=apply&rc_service=reboot' | rcurl -o "$W/apply.out" --data-binary @- "$URL/applyapp.cgi"
    LOGGED_IN=0
    echo "REBOOTING"
    return 0
  fi
  write_backup "$_backup" "$W/old.tsv" "$_svcs" "$_m" "$_fw" || { echo "REFUSED: could not write the backup $_backup; nothing changed" >&2; return 4; }
  echo "BACKUP $_backup"
  mkdir -p "$STATE_DIR" 2>/dev/null && date '+%Y %m %d %H %M %S' >> "$STATE_DIR/applies.log"
  set -- --data-urlencode "action_mode=apply" --data-urlencode "rc_service=$_svcs"
  while IFS="$US" read -r _kind _a _b _c; do set -- "$@" --data-urlencode "$_a=$_c"; done < "$W/plan.okus"
  _sent=1
  rcurl -o "$W/apply.out" "$@" "$URL/applyapp.cgi" || _sent=0
  if [ "$_sent" = 1 ] && grep -q '"modify"' "$W/apply.out"; then echo "SENT $(tr -d '\n' < "$W/apply.out" | cut -c1-120)"
  else echo "SENT? the router did not confirm the request; it may still have taken it"; fi

  _rc=0
  if ! wait_for_router "$_svcs"; then
    while IFS="$US" read -r _kind _a _b _c; do printf 'UNVERIFIED\t%s\t%s\t%s\t(the router did not answer after the change)\n' "$_a" "$_b" "$_c"; done < "$W/plan.okus"
    return 7
  fi
  # shellcheck disable=SC2086 # word list on purpose
  nvram_read $_keys > "$W/new.tsv"
  while IFS="$US" read -r _kind _a _b _c; do
    _old=$(get "$_a" "$W/old.tsv")
    if ! grep -q "^$_a$TAB" "$W/new.tsv"; then printf 'UNVERIFIED\t%s\t%s\t%s\t(could not read it back)\n' "$_a" "$_old" "$_c"; _rc=7
    elif [ "$(get "$_a" "$W/new.tsv")" = "$_c" ]; then printf 'CHANGED\t%s\t%s\t%s\n' "$_a" "$_old" "$_c"
    else printf 'NOT_CHANGED\t%s\t%s\t%s\t(router reports %s)\n' "$_a" "$_old" "$_c" "$(get "$_a" "$W/new.tsv")"; _rc=7; fi
  done < "$W/plan.okus"
  case "$_svcs" in *restart_wireless*)
    appget "wl_control_channel(appobj)" "$W/chan.json"
    chan_facts "$W/chan.json" | awk -F'\t' '{ printf "LIVE\twl%s channel\t%s\n", $1, $2 }' ;;
  esac
  logout
  return "$_rc"
}

case "${1:-}" in
  probe)
    if probe_router; then
      printf 'router.reachable\t1\nrouter.login_type\t%s\n' "$P_LOGIN"
      [ -n "$P_MODEL" ] && printf 'router.model\t%s\n' "$P_MODEL"
      printf 'router.locked\t%s\nrouter.captcha\t%s\n' "$P_LOCKED" "$P_CAPTCHA"
    else printf 'router.reachable\t0\n'; fi ;;
  survey) survey ;;
  read)
    shift
    # Only settings this skill reads or writes anyway; never anything else.
    for _k in "$@"; do
      case " $(printf '%s' "$READ_KEYS" | tr '\n' ' ') $WRITE_KEYS " in *" $_k "*) ;; *) die "router.sh: $_k is not a setting this skill reads" ;; esac
    done
    login || { echo "LOGIN $LOGIN_STATUS" >&2; exit 3; }
    nvram_read "$@" odmpid productid
    logout ;;
  apply)
    [ $# -ge 3 ] || die "usage: router.sh apply PLAN BACKUP --yes [--allow-security]"
    [ "${4:-}" = --yes ] || die "router.sh: apply changes router settings; add --yes once the owner has said yes"
    _s=0; [ "${5:-}" = --allow-security ] && _s=1
    apply_plan "$2" "$3" "$_s" ;;
  --version) echo "network-skill router.sh $NETWORK_SKILL_VERSION" ;;
  -h|--help|'') sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) die "router.sh: unknown command: $1" ;;
esac
