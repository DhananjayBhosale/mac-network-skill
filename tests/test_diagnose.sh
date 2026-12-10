#!/usr/bin/env bash
# diagnose.awk: facts in, ranked causes and fix plans out.
. "$(dirname "$0")/helpers.sh"

# Healthy base: good 5 GHz link, quick pings and DNS, router logged in and idle.
base() {
  cat <<'E'
mac.os	Darwin
mac.iface_kind	wifi
wifi.connected	1
wifi.band	5
wifi.channel	149
wifi.width	80
wifi.rssi	-45
wifi.noise	-95
wifi.snr	50
wifi.rate	1200
wifi.nb.total	2
wifi.nb.overlap	0
ping.router.ok	1
ping.router.sent	40
ping.router.loss	0
ping.router.avg	3
ping.router.jitter	1
ping.cf.ok	1
ping.cf.sent	40
ping.cf.loss	0
ping.cf.avg	9
ping.gg.ok	1
ping.gg.sent	40
ping.gg.loss	0
ping.gg.avg	10
dns.system.ms	12
dns.cf.ms	10
dns.system.fail	0
dns.system.via_router	1
vpn.active	0
proxy.on	0
relay	off
router.login	ok
router.fw	3.0.0.6.102_37526_0
router.fw_kind	stock
router.fw_update	0
router.cpu_pct	20
router.cpu_max_pct	30
router.mem_pct	50
router.wan.rx_mbps	3
router.wan.tx_mbps	1
router.clients.total	8
router.clients.weak	0
router.log.lines	100
router.log.wan_drops	0
router.log.radar	0
router.log.deauth	0
router.nv.qos_enable	0
router.nv.qos_type	1
router.nv.qos_obw	0
router.nv.qos_ibw	0
router.nv.TM_EULA	1
router.nv.bwdpi_db_enable	1
router.nv.wrs_protect_enable	1
router.nv.wrs_mals_enable	1
router.nv.acs_dfs	1
router.nv.wl1_bw_160	1
router.nv.wl1_chanspec	0
router.nv.wl0_chanspec	0
router.nv.wl0_bw	0
router.nv.wan0_dnsenable_x	1
router.nv.wan0_dns1_x
router.nv.wan0_dns2_x
router.nv.smart_connect_x	1
router.nv.wl0_nband	2
router.nv.wl1_nband	1
E
}
# scenario KEY=VALUE... - the base with some facts replaced (later lines win).
scenario() { { base; for kv in "$@"; do printf '%s\t%s\n' "${kv%%=*}" "${kv#*=}"; done; } > "$FAKE/facts"
  awk -F'\t' -f "$SCRIPTS/diagnose.awk" "$FAKE/facts" > "$OUT/last"; }
top() { awk -F'\t' '$1=="F"{print $2 "\t" $3}' "$OUT/last" | sort -k1,1nr | head -1 | cut -f2; }
finding() { awk -F'\t' -v id="$1" '$1=="F" && $3==id {f=1} END{exit !f}' "$OUT/last"; }
score() { awk -F'\t' -v id="$1" '$1=="F" && $3==id {print $2}' "$OUT/last"; }
change() { grep -q "^P	$1	$2	$3	$4\$" "$OUT/last"; }
ready() { awk -F'\t' -v id="$1" '$1=="X" && $2==id {print $4}' "$OUT/last"; }

echo "-- healthy"
scenario
check "no cause scores 30 or more" sh -c "! awk -F'\t' '\$1==\"F\" && \$2>=30' '$OUT/last' | grep -q ."
check "signal listed as fine" grep -q '^OK	Wi-Fi signal' "$OUT/last"
check "no fixes offered" not grep -q '^X' "$OUT/last"

echo "-- bufferbloat"
scenario nq.ok=1 nq.dl=172.6 nq.ul=109.0 nq.idle_ms=75 nq.loaded_ms=176 nq.added_ms=102 nq.rpm=340 nq.grade=Medium
check "top cause is bufferbloat" [ "$(top)" = bufferbloat ]
check "score 65 for +102 ms" [ "$(score bufferbloat)" = 65 ]
check "QoS on" change qos-adaptive qos_enable 0 1
check "adaptive type already 1: not listed" not grep -q '^P	qos-adaptive	qos_type' "$OUT/last"
check "download limit 90% in kbit/s" change qos-adaptive qos_ibw 0 155340
check "upload limit 90% in kbit/s" change qos-adaptive qos_obw 0 98100
check "QoS fix ready" [ "$(ready qos-adaptive)" = yes ]
check "QoS restarts qos and firewall only" sh -c "[ \"\$(grep '^S	qos-adaptive' '$OUT/last' | cut -f3 | paste -sd, -)\" = restart_qos,restart_firewall ]"
scenario nq.ok=1 nq.dl=172.6 nq.ul=109.0 nq.idle_ms=75 nq.loaded_ms=176 nq.added_ms=102 nq.rpm=340 router.nv.TM_EULA=0
check "QoS blocked until the terms are accepted" sh -c "[ \"\$(awk -F'\t' '\$1==\"X\" && \$2==\"qos-adaptive\"{print \$4}' '$OUT/last')\" != yes ]"
scenario nq.ok=1 nq.idle_ms=20 nq.loaded_ms=40 nq.added_ms=20 nq.rpm=1500
check "+20 ms is fine" not finding bufferbloat

echo "-- weak signal and wrong band"
scenario wifi.rssi=-79 wifi.snr=11 wifi.rate=26
check "weak signal found" finding weak-signal
check "weak signal is strong" [ "$(score weak-signal)" = 75 ]
scenario wifi.band=2.4 wifi.channel=6 wifi.rssi=-50 wifi.rate=144
check "strong 2.4 GHz: wrong band" finding wrong-band

echo "-- crowded channel"
scenario wifi.band=2.4 wifi.channel=6 wifi.rssi=-60 wifi.rate=144 wifi.nb.overlap=6 wifi.nb.ch.6=4 wifi.nb.ch.4=2 wifi.nb.ch.11=1 wifi.nb.ch.1=0 router.nv.wl0_chanspec=6
check "crowded 2.4 GHz found" finding crowded-channel
check "moves to channel 11 (least crowded)" change channel-2g wl0_chanspec 6 11
check "and to 20 MHz" change channel-2g wl0_bw 0 1
scenario wifi.nb.overlap=3 wifi.nb.blk.149=3 wifi.nb.blk.36=1
check "a good link makes a busy 5 GHz channel minor" [ "$(score crowded-channel)" = 15 ]
check "no channel fix on 5 GHz" not grep -q '^X	channel-' "$OUT/last"

echo "-- DFS"
scenario router.log.radar=4 wifi.channel=52
check "radar events found" finding dfs
check "turns off DFS in auto channel" change no-dfs acs_dfs 1 0
check "turns off 160 MHz" change no-dfs wl1_bw_160 1 0
check "Wi-Fi restart named" grep -q '^S	no-dfs	restart_wireless' "$OUT/last"
check "interruption mentions Wi-Fi" sh -c "grep '^X	no-dfs' '$OUT/last' | grep -q 'Wi-Fi restarts'"
scenario wifi.channel=100
check "DFS channel without radar is minor" [ "$(score dfs-channel)" = 15 ]
check "and offers no fix" not grep -q '^X	no-dfs' "$OUT/last"

echo "-- router CPU"
scenario router.cpu_pct=88 router.cpu_max_pct=95
check "CPU found" finding router-cpu
check "Traffic Analyzer off offered" change traffic-analyzer-off bwdpi_db_enable 1 0
check "AiProtection off only when named" sh -c "grep '^X	aiprotection-off' '$OUT/last' | cut -f3 | grep -qx 1"
check "AiProtection fix lists every sub-switch that is on" change aiprotection-off wrs_mals_enable 1 0
scenario router.cpu_pct=88 router.cpu_max_pct=95 router.nv.bwdpi_db_enable=0 router.nv.wrs_protect_enable=0
check "nothing to turn off: suggests a restart" grep -q '^X	reboot	1' "$OUT/last"

echo "-- internet provider"
scenario ping.cf.loss=15 ping.gg.loss=10
check "loss beyond the router" [ "$(top)" = isp-loss ]
scenario ping.cf.loss=100 ping.gg.loss=100
check "no internet" [ "$(top)" = no-internet ]
scenario router.log.wan_drops=6
check "WAN drops" [ "$(score wan-drops)" = 75 ]
scenario plan.down=500 nq.ok=1 nq.dl=180 nq.ul=50 nq.idle_ms=20 nq.loaded_ms=30 nq.added_ms=10
check "below plan" finding below-plan
scenario ping.router.loss=10
check "loss on the Wi-Fi link" [ "$(top)" = lan-loss ]
check "Wi-Fi loss is not blamed on the provider" not finding isp-loss

echo "-- DNS"
scenario dns.system.ms=350 dns.cf.ms=15
check "slow DNS" finding slow-dns
check "router DNS fix" change dns-cloudflare wan0_dns1_x "" 1.1.1.1
check "WAN restart named" grep -q '^S	dns-cloudflare	restart_wan_if_0' "$OUT/last"
check "router DNS fix ready" [ "$(ready dns-cloudflare)" = yes ]
scenario dns.system.ms=350 dns.cf.ms=15 dns.system.via_router=0
check "DNS not through the router: no router fix" not grep -q '^X	dns-cloudflare' "$OUT/last"
scenario dns.system.ms=350 dns.cf.ms=15 router.nv.wan0_dnsenable_x=0 router.nv.wan0_dns1_x=192.168.1.53
check "DNS servers set by hand are kept" sh -c "awk -F'\t' '\$1==\"X\" && \$2==\"dns-cloudflare\"{print \$4}' '$OUT/last' | grep -q 'set by hand (192.168.1.53)'"

echo "-- Mac settings, firmware, other devices"
scenario vpn.active=1 vpn.names=Work
check "VPN found" finding mac-vpn
scenario proxy.on=1 relay=on
check "proxy found" finding mac-proxy
check "Private Relay found" finding private-relay
scenario router.fw_update=1 router.fw_update_version=3.0.0.6_102_38000
check "firmware update recommended" finding old-firmware
check "firmware is never a router fix" not grep -q '^X	.*irmware' "$OUT/last"
scenario router.clients.weak=1 "router.client.weak.1=Kitchen phone|2.4|-78|26"
check "weak device named" sh -c "grep '^F.*weak-clients' '$OUT/last' | grep -q 'Kitchen phone'"
scenario nq.ok=1 nq.dl=120 nq.ul=40 nq.idle_ms=20 nq.loaded_ms=30 nq.added_ms=10 wifi.rate=144 wifi.rssi=-66
check "Wi-Fi link limits speed" finding wifi-limit
scenario router.wan.rx_mbps=150 nq.ok=1 nq.dl=172 nq.ul=100 nq.idle_ms=20 nq.loaded_ms=30 nq.added_ms=10
check "busy line" finding busy-line

echo "-- symptoms and risk factors"
kind() { awk -F'\t' -v id="$1" '$1=="F" && $3==id {print $4}' "$OUT/last"; }
scenario router.fw_update=1 vpn.active=1 vpn.names=Tunnel proxy.on=1
check "firmware is a risk, not a symptom" [ "$(kind old-firmware)" = risk ]
check "a VPN that is not the default route is small" [ "$(score mac-vpn)" = 15 ]
check "a proxy is a risk" [ "$(kind mac-proxy)" = risk ]
scenario ping.cf.loss=5 ping.gg.loss=5 router.wan.rx_mbps=120 plan.down=150
check "loss on a full line is not blamed on the provider" [ "$(score isp-loss)" = 40 ]
check "the busy line is named" finding busy-line
scenario ping.cf.loss=5 ping.gg.loss=5
check "loss on a quiet line points at the provider" [ "$(score isp-loss)" = 70 ]
scenario ping.router.loss=2.5
check "one lost ping in 40 is not a cause" not finding lan-loss
scenario nq.ok=1 nq.dl=172.6 nq.ul=109.0 nq.idle_ms=75 nq.loaded_ms=176 nq.added_ms=102
check "bufferbloat is a symptom" [ "$(kind bufferbloat)" = symptom ]

echo "-- QoS is offered only when the measurement can be trusted"
BLOAT="nq.ok=1 nq.dl=60 nq.ul=20 nq.idle_ms=40 nq.loaded_ms=200 nq.added_ms=160"
# shellcheck disable=SC2086 # word list on purpose
scenario $BLOAT wifi.rssi=-72 wifi.snr=20 wifi.rate=86
check "weak Wi-Fi during the test: blocked" sh -c "awk -F'\t' '\$1==\"X\" && \$2==\"qos-adaptive\"{print \$4}' '$OUT/last' | grep -q 'Wi-Fi link'"
# shellcheck disable=SC2086
scenario $BLOAT router.nv.qos_enable=1 router.nv.qos_ibw=90000 router.nv.qos_obw=30000
check "QoS already on: never ratchets the limit down" sh -c "! grep -q '^P	qos-adaptive	qos_ibw' '$OUT/last' || [ \"\$(awk -F'\t' '\$1==\"X\" && \$2==\"qos-adaptive\"{print \$4}' '$OUT/last')\" != yes ]"
check "QoS already on: blocked" [ "$(ready qos-adaptive)" = "QoS is already on; lower its limits by hand in small steps instead" ]
# shellcheck disable=SC2086
scenario $BLOAT router.cpu_pct=85
check "busy router processor: QoS blocked" [ "$(ready qos-adaptive)" = "the router's processor is already busy, and Adaptive QoS adds load" ]
scenario nq.ok=1 nq.dl=60 nq.idle_ms=40 nq.loaded_ms=200 nq.added_ms=160
check "no upload measured: blocked" [ "$(ready qos-adaptive)" = "needs a measured speed: run the deep check first" ]
check "no upload measured: no zero limit written" not grep -q '^P	qos-adaptive	qos_obw' "$OUT/last"
# shellcheck disable=SC2086
scenario $BLOAT plan.down=500
check "far below the plan: blocked" [ "$(ready qos-adaptive)" = "the measured speed is far below your plan; fix that first" ]

echo "-- DFS fix keeps radio settings consistent"
scenario router.log.radar=1 router.nv.wl1_chanspec=100/80
check "fixed DFS channel goes back to automatic" change no-dfs wl1_chanspec 100/80 0
scenario router.log.radar=1 router.nv.wl1_chanspec=36/160
check "a 160 MHz channel spanning DFS goes back to automatic" change no-dfs wl1_chanspec 36/160 0
scenario router.log.radar=1 router.nv.wl1_chanspec=149/80
check "a non-DFS fixed channel is kept" not grep -q '^P	no-dfs	wl1_chanspec' "$OUT/last"
scenario router.log.radar=1 router.nv.wl1_bw=5
check "unknown width value: blocked" sh -c "[ \"\$(awk -F'\t' '\$1==\"X\" && \$2==\"no-dfs\"{print \$4}' '$OUT/last')\" != yes ]"
scenario router.log.radar=1 router.nv.acs_dfs=0 router.nv.wl1_bw_160=0
check "already off DFS: nothing to change" not grep -q '^P	no-dfs' "$OUT/last"

echo "-- radios must be the expected bands"
scenario router.log.radar=1 router.nv.wl1_nband=2
check "radio 1 not 5 GHz: no-dfs blocked" sh -c "awk -F'\t' '\$1==\"X\" && \$2==\"no-dfs\"{print \$4}' '$OUT/last' | grep -q 'not reported as the 5 GHz radio'"
scenario router.log.radar=1
check "radio 1 is 5 GHz: no-dfs ready" [ "$(ready no-dfs)" = yes ]
scenario wifi.band=2.4 wifi.channel=6 wifi.rate=144 wifi.nb.overlap=7 wifi.nb.ch.6=7 router.nv.wl0_nband=1
check "radio 0 not 2.4 GHz: channel-2g blocked" sh -c "awk -F'\t' '\$1==\"X\" && \$2==\"channel-2g\"{print \$4}' '$OUT/last' | grep -q 'not reported as the 2.4 GHz radio'"

echo "-- Wi-Fi details unreadable"
scenario wifi.connected=0
check "Wi-Fi in use but unreadable is said" grep -q '^NC	Wi-Fi details: could not be read' "$OUT/last"
scenario router.login=no_hwaddr
check "unknown hardware address explained" grep -q '^NC	Router: its hardware address could not be read' "$OUT/last"
scenario router.pinned_now=02:00:00:00:00:aa router.model=RT-EXAMPLE
check "first login asks the owner to check the router" grep -q '^OK	First login: this router (RT-EXAMPLE, hardware address 02:00:00:00:00:aa)' "$OUT/last"

echo "-- not logged in to the router"
scenario router.login=no_credentials nq.ok=1 nq.dl=172.6 nq.ul=109.0 nq.idle_ms=75 nq.loaded_ms=176 nq.added_ms=102
check "says how to save the login" grep -q '^NC	Router: no login saved. Save it once in Terminal: security add-generic-password -s asus-router -a <admin-username> -w' "$OUT/last"
check "fix waits for the login" sh -c "awk -F'\t' '\$1==\"X\" && \$2==\"qos-adaptive\"' '$OUT/last' | grep -q ."
check "Low Data Mode listed as not checked" grep -q '^NC	Low Data Mode' "$OUT/last"

finish
