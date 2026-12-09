#!/usr/bin/env bash
# mac.sh - read-only checks on this computer. Prints "key<TAB>value" facts.
#
# Usage: mac.sh [--deep]
#   default  Wi-Fi link, ping to the router and the internet, DNS lookup times,
#            interface errors, VPN, proxy, iCloud Private Relay, busiest apps.
#   --deep   also runs Apple's networkQuality load test (about 20 seconds of full
#            load on the internet line), a 30-second ping series, and a ping over
#            each other active network interface for a Wi-Fi vs wired comparison.

set -u
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"
# shellcheck source=parse.sh
. "$SCRIPT_DIR/parse.sh"

DEEP=0
case "${1:-}" in --deep) DEEP=1 ;; '') ;; *) die "mac.sh: unknown option: $1" ;; esac

W=$(mktemp -d "${TMPDIR:-/tmp}/network-mac.XXXXXX") || exit 1
trap 'rm -rf "$W"' EXIT
trap 'exit 130' INT TERM
FACTS="$W/facts"; : > "$FACTS"

fact mac.os "$NET_OS"

# ------------------------------------------------------------- interfaces
IFACE=""; GW=""
if [ "$IS_MAC" = 1 ]; then
  route -n get default > "$W/route" 2>/dev/null
  IFACE=$(awk '/interface:/{print $2; exit}' "$W/route")
  GW=$(awk '/gateway:/{print $2; exit}' "$W/route")
else
  IFACE=$(ip route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") {print $(i+1); exit}}')
  GW=$(ip route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "via") {print $(i+1); exit}}')
fi
fact mac.iface "$IFACE"

KIND=other; WIFI_DEV=""
if [ "$IS_MAC" = 1 ] && have networksetup; then
  networksetup -listallhardwareports 2>/dev/null > "$W/ports"
  WIFI_DEV=$(awk '/^Hardware Port: (Wi-Fi|AirPort)/{getline; print $2; exit}' "$W/ports")
  if [ -n "$IFACE" ]; then
    _port=$(awk -v d="$IFACE" '/^Hardware Port:/{p=$0; sub(/^Hardware Port: /, "", p)} /^Device:/ && $2==d {print p; exit}' "$W/ports")
    case "$_port" in Wi-Fi|AirPort) KIND=wifi ;; *Ethernet*|*LAN*|*Thunderbolt*|*USB*) KIND=wired ;; esac
    case "$IFACE" in utun*|ipsec*|ppp*) KIND=vpn ;; esac
  fi
  # With a full-tunnel VPN the default route is the tunnel. The home router is
  # still the Wi-Fi interface's router.
  if [ "$KIND" = vpn ] && [ -n "$WIFI_DEV" ] && have ipconfig; then
    _r=$(ipconfig getoption "$WIFI_DEV" router 2>/dev/null)
    [ -n "$_r" ] && GW=$_r
  fi
fi
fact mac.iface_kind "$KIND"
if [ -n "$GW" ]; then fact gw.present 1; else fact gw.present 0; fi

# ------------------------------------------------------------------ Wi-Fi
if [ "$IS_MAC" = 1 ] && have system_profiler; then
  with_timeout 25 system_profiler SPAirPortDataType > "$W/airport" 2>/dev/null
  parse_airport < "$W/airport" >> "$FACTS"
fi

# ------------------------------------------------------------------- ping
ping_args() { # COUNT INTERVAL
  if [ "$IS_MAC" = 1 ]; then printf '%s\n' -q -c "$1" -i "$2" -t $(( $1 + 10 ))
  else printf '%s\n' -q -c "$1" -i "$2" -w $(( $1 + 10 )); fi
}
run_ping() { # PREFIX HOST COUNT INTERVAL [extra args]
  _p=$1; _h=$2; _c=$3; _i=$4; shift 4
  # shellcheck disable=SC2046 # ping_args prints one option per line
  ping $(ping_args "$_c" "$_i") "$@" "$_h" 2>/dev/null | parse_ping "$_p" > "$W/ping.$_p"
}
COUNT=40; INTERVAL=0.2
[ -n "$GW" ] && run_ping ping.router "$GW" "$COUNT" "$INTERVAL" &
run_ping ping.cf 1.1.1.1 "$COUNT" "$INTERVAL" &
run_ping ping.gg 8.8.8.8 "$COUNT" "$INTERVAL" &
wait
cat "$W"/ping.* >> "$FACTS" 2>/dev/null

# -------------------------------------------------------------------- DNS
# Three names, each looked up through the system's DNS server and through 1.1.1.1.
# The median of the three is reported.
if have dig; then
  for _srv in system cf; do
    : > "$W/dns.$_srv"; : > "$W/dns.fail.$_srv"
    for _name in apple.com wikipedia.org github.com; do
      if [ "$_srv" = system ]; then _t=$(dig +tries=1 +time=3 "$_name" 2>/dev/null | parse_dig)
      else _t=$(dig @1.1.1.1 +tries=1 +time=3 "$_name" 2>/dev/null | parse_dig); fi
      if [ -n "$_t" ]; then echo "$_t" >> "$W/dns.$_srv"; else echo fail >> "$W/dns.fail.$_srv"; fi
    done
    _med=$(grep -E '^[0-9]+$' "$W/dns.$_srv" | sort -n | awk '{a[NR]=$1} END{if (NR) print a[int((NR+1)/2)]}')
    [ -n "$_med" ] && fact "dns.$_srv.ms" "$_med"
    fact "dns.$_srv.fail" "$(wc -l < "$W/dns.fail.$_srv" | tr -d ' ')"
  done
  _srvaddr=$(dig +tries=1 +time=3 apple.com 2>/dev/null | sed -n 's/^;; SERVER: \([^#]*\)#.*/\1/p' | head -1)
  if [ -n "$_srvaddr" ] && [ "$_srvaddr" = "$GW" ]; then fact dns.system.via_router 1
  elif [ -n "$_srvaddr" ]; then fact dns.system.via_router 0; fi
fi

# ------------------------------------------------------- interface errors
if [ "$IS_MAC" = 1 ] && [ -n "$IFACE" ]; then
  netstat -I "$IFACE" 2>/dev/null | parse_netstat "$IFACE" >> "$FACTS"
elif [ -n "$IFACE" ] && [ -d "/sys/class/net/$IFACE/statistics" ]; then
  _s=/sys/class/net/$IFACE/statistics
  fact if.ipkts "$(cat "$_s/rx_packets")"; fact if.ierrs "$(cat "$_s/rx_errors")"
  fact if.opkts "$(cat "$_s/tx_packets")"; fact if.oerrs "$(cat "$_s/tx_errors")"
fi

# ------------------------------------------------- VPN, proxy, Private Relay
if [ "$IS_MAC" = 1 ]; then
  _vpn=$(scutil --nc list 2>/dev/null | awk '/\(Connected\)/{ if (match($0, /"[^"]+"/)) print substr($0, RSTART + 1, RLENGTH - 2) }' | paste -sd, -)
  # Tunnels that hold an IPv4 address (WireGuard, Tailscale and similar). macOS's own
  # tunnels carry only IPv6 link addresses, so they do not count.
  _tun=$(ifconfig 2>/dev/null | awk '/^[a-z]/{ifc=$1; sub(/:$/, "", ifc)} /^\tinet / && ifc ~ /^(utun|ipsec|ppp|tun|wg)/ {print ifc}' | sort -u | paste -sd, -)
  _n=0; [ -n "$_vpn" ] && _n=$(printf '%s' "$_vpn" | awk -F, '{print NF}')
  [ -z "$_vpn" ] && [ -n "$_tun" ] && _n=$(printf '%s' "$_tun" | awk -F, '{print NF}')
  fact vpn.active "$_n"
  [ -n "$_vpn" ] && fact vpn.names "$_vpn"
  [ -n "$_tun" ] && fact vpn.tunnels "$_tun"
  [ "$KIND" = vpn ] && fact vpn.default_route 1
  _px=$(scutil --proxy 2>/dev/null | awk '/(HTTPEnable|HTTPSEnable|SOCKSEnable|ProxyAutoConfigEnable) : 1/{n++} END{print n+0}')
  fact proxy.on "$([ "$_px" -gt 0 ] && echo 1 || echo 0)"
  # iCloud Private Relay keeps its state in a preferences file. Built-in tools only.
  _pref="$HOME/Library/Preferences/com.apple.networkserviceproxy.plist"
  _relay=unknown
  if [ -f "$_pref" ] && have plutil; then
    plutil -extract NSPServiceStatusManagerInfo raw -o - "$_pref" 2>/dev/null | base64 -D > "$W/nsp.bin" 2>/dev/null
    if [ -s "$W/nsp.bin" ] && plutil -convert xml1 -o "$W/nsp.xml" "$W/nsp.bin" 2>/dev/null; then
      _st=$(awk '/<key>PrivacyProxyServiceStatus<\/key>/{getline; gsub(/[^0-9]/, ""); print; exit}' "$W/nsp.xml")
      case "$_st" in 1) _relay=on ;; 0|2|3) _relay=off ;; esac
    fi
  fi
  fact relay "$_relay"
fi

# --------------------------------------------------------- busiest apps
if [ "$IS_MAC" = 1 ] && have nettop; then
  with_timeout 10 nettop -P -L 2 -s 2 -d -x -J bytes_in,bytes_out 2>/dev/null | parse_nettop 2 >> "$FACTS"
fi

# ------------------------------------------------------------------- deep
if [ "$DEEP" = 1 ]; then
  if have networkQuality; then
    with_timeout 90 networkQuality -v > "$W/nq" 2>&1
    parse_nq < "$W/nq" >> "$FACTS"
  else
    fact nq.ok 0; fact nq.missing 1
  fi
  # 30 seconds of pings, to catch short drops.
  [ -n "$GW" ] && run_ping series.router "$GW" 60 0.5 &
  run_ping series.cf 1.1.1.1 60 0.5 &
  wait
  cat "$W"/ping.series.* >> "$FACTS" 2>/dev/null
  # Wi-Fi vs wired: ping the router over every other active interface on the same network.
  if [ "$IS_MAC" = 1 ] && [ -n "$GW" ]; then
    _net=${GW%.*}.
    ifconfig 2>/dev/null | awk -v net="$_net" '/^[a-z]/{ifc=$1; sub(/:$/, "", ifc)} /^\tinet / && index($2, net) == 1 {print ifc}' |
      while read -r _if; do
        [ "$_if" = "$IFACE" ] && continue
        _k=wired; [ "$_if" = "$WIFI_DEV" ] && _k=wifi
        run_ping "alt.$_k" "$GW" 20 0.2 -b "$_if"
        cat "$W/ping.alt.$_k" >> "$FACTS"
        fact "alt.$_k.iface" "$_if"
      done
  fi
fi

cat "$FACTS"
