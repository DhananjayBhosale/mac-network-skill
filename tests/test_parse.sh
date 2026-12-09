#!/usr/bin/env bash
# Parsers: recorded tool output in, facts out.
. "$(dirname "$0")/helpers.sh"
# shellcheck source=../skills/network/scripts/lib.sh
. "$SCRIPTS/lib.sh"
# shellcheck source=../skills/network/scripts/parse.sh
. "$SCRIPTS/parse.sh"

echo "-- Wi-Fi (system_profiler)"
parse_airport < "$FIX/airport-good.txt" > "$OUT/last"
check "connected" fact_is wifi.connected 1
check "channel 149" fact_is wifi.channel 149
check "band 5" fact_is wifi.band 5
check "width 80" fact_is wifi.width 80
check "signal -36" fact_is wifi.rssi -36
check "noise -95" fact_is wifi.noise -95
check "SNR 59" fact_is wifi.snr 59
check "link rate 1200" fact_is wifi.rate 1200
check "PHY mode" fact_is wifi.phy 802.11ax
check "own network's 2.4 GHz band is not a neighbour" fact_is wifi.nb.total 3
check "one neighbour overlaps the 149/80 block" fact_is wifi.nb.overlap 1
check "neighbour per 5 GHz block" fact_is wifi.nb.blk.36 1
check "network names are not printed" not has_line 'Neighbour'
check "own network name is not printed" not has_line 'HomeNet'

parse_airport < "$FIX/airport-weak24.txt" > "$OUT/last"
check "2.4 GHz band" fact_is wifi.band 2.4
check "2.4 GHz width 40" fact_is wifi.width 40
check "weak signal -79" fact_is wifi.rssi -79
check "neighbours within 4 channels of 6 overlap; a faint one does not count" fact_is wifi.nb.overlap 5
check "per-channel count" fact_is wifi.nb.ch.6 2
parse_airport < "$FIX/airport-off.txt" > "$OUT/last"
check "Wi-Fi off: not connected" fact_is wifi.connected 0
check "Wi-Fi off: no channel" not has_line 'wifi.channel'

echo "-- ping"
parse_ping p < "$FIX/ping-mac.txt" > "$OUT/last"
check "macOS ping average" fact_is p.avg 4.168
check "macOS ping jitter (stddev)" fact_is p.jitter 0.559
check "macOS ping loss" fact_is p.loss 0
parse_ping p < "$FIX/ping-mac-loss.txt" > "$OUT/last"
check "loss 15%" fact_is p.loss 15
parse_ping p < "$FIX/ping-mac-dead.txt" > "$OUT/last"
check "100% loss" fact_is p.loss 100
check "no average without replies" not has_line 'p.avg'
parse_ping p < "$FIX/ping-linux.txt" > "$OUT/last"
check "Linux ping loss" fact_is p.loss 5
check "Linux ping average" fact_is p.avg 0.633
check "Linux jitter (mdev)" fact_is p.jitter 0.180
printf '' | parse_ping p > "$OUT/last"
check "no output: not ok" fact_is p.ok 0

echo "-- dig, netstat"
check "dig query time" [ "$(parse_dig < "$FIX/dig-ok.txt")" = 23 ]
check "dig timeout gives nothing" [ -z "$(parse_dig < "$FIX/dig-fail.txt")" ]
parse_netstat en0 < "$FIX/netstat.txt" > "$OUT/last"
check "input errors" fact_is if.ierrs 12
check "output errors" fact_is if.oerrs 3
check "input packets" fact_is if.ipkts 34510374

echo "-- networkQuality"
parse_nq < "$FIX/nq-v.txt" > "$OUT/last"
check "download Mbps" fact_is nq.dl 172.6
check "upload Mbps" fact_is nq.ul 109.0
check "RPM" fact_is nq.rpm 340
check "loaded latency ms" fact_is nq.loaded_ms 176
check "idle latency ms" fact_is nq.idle_ms 75
check "added latency" fact_is nq.added_ms 102
check "grade" fact_is nq.grade Medium
parse_nq < "$FIX/nq-old.txt" > "$OUT/last"
check "old format: Gbps converted" fact_is nq.dl 1200.0
check "old format: upload" fact_is nq.ul 21.1
check "old format: RPM" fact_is nq.rpm 150
check "old format: latency from RPM" fact_is nq.loaded_ms 400
printf 'error\n' | parse_nq > "$OUT/last"
check "garbage: not ok" fact_is nq.ok 0

echo "-- nettop"
parse_nettop 2 < "$FIX/nettop.txt" > "$OUT/last"
check "busiest app from the last sample" fact_is app.1.name "Sync Agent"
check "its bytes in" fact_is app.1.in 24000000
check "second app" fact_is app.2.name "Browser Helper"
check "name with a comma" fact_is app.4.name "Odd, Name"

echo "-- router log"
NOW="2026 12 09 13 00 00"
html_textarea < "$FIX/router/log.html" | parse_syslog "$NOW" 1036800 "" > "$OUT/last"
check "WAN drop in the last day" fact_is router.log.wan_drops 1
check "radar events" fact_is router.log.radar 1
check "deauth messages" fact_is router.log.deauth 1
check "log lines" fact_is router.log.lines 6
check "hours covered" fact_is router.log.hours 3
html_textarea < "$FIX/router/log.html" | parse_syslog "2026 12 11 13 00 00" 1036800 "" > "$OUT/last"
check "events older than a day are left out" fact_is router.log.wan_drops 0
html_textarea < "$FIX/router/log.html" | parse_syslog "$NOW" 11000 "" > "$OUT/last"
check "events just after a router start are left out" fact_is router.log.wan_drops 0
printf '2026 12 09 10 00 00\n' > "$FAKE/applies"
html_textarea < "$FIX/router/log.html" | parse_syslog "$NOW" 1036800 "$FAKE/applies" > "$OUT/last"
check "events just after this skill's own change are left out" fact_is router.log.wan_drops 0
check "other events still counted" fact_is router.log.radar 1
{ for i in 1 2 3 4 5 6 7 8 9 10 11 12; do echo "Dec  9 12:30:0$((i % 10)) wlceventd: eth6: Deauth_ind 02:00:00:00:00:1$((i % 10))"; done; } |
  parse_syslog "$NOW" 1036800 "" > "$OUT/last"
check "deauth burst: peak per minute" fact_is router.log.deauth_peak 12
printf 'Jan  1 05:30:00 boot before the clock was set\n' | parse_syslog "$NOW" "" "" > "$OUT/last"
check "a line from last January is outside the window" fact_is router.log.wan_drops 0
html_textarea < "$FIX/router/log.html" > "$OUT/last"
check "html entity &amp; decoded" has_line 'radar detected on channel 52 & moved'

echo "-- JSON readers"
for r in jq python3 plain; do
  case $r in jq) command -v jq >/dev/null || continue ;; python3) command -v python3 >/dev/null || continue ;; esac
  printf '{"firmver":"3.0.0.6","buildno":"102_37526"}' > "$FAKE/nv.json"
  NETWORK_SKILL_JSON=$r json_flatten "$FAKE/nv.json" > "$OUT/last"
  check "$r: flat nvram object" fact_is buildno 102_37526
  if [ "$r" != plain ]; then
    NETWORK_SKILL_JSON=$r json_flatten "$FIX/router/clients.json" > "$OUT/last"
    check "$r: nested client list" fact_is "get_clientlist.02:00:00:00:00:11.rssi" -78
  fi
done
printf 'a\tb c\nweird"key\tq\\x\n' > "$FAKE/kv"
json_object "$FAKE/kv" > "$OUT/last"
if command -v jq >/dev/null; then check "json_object is valid JSON" sh -c "jq -e . '$OUT/last' >/dev/null"; fi

finish
