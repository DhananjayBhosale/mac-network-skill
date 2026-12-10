#!/usr/bin/env bash
# router.sh against a fake ASUS router: login, survey, apply, safety.
. "$(dirname "$0")/helpers.sh"
install_router_shims
install_mac_shims

ev() { grep -q -- "$1" "$RT/events"; }
count_ev() { grep -c -- "$1" "$RT/events"; }
PIN="$H/.config/network-skill/router-pin"
login_ready() { reset_router; printf 'stamp-1' > "$RT/keychain"; }

echo "-- probe (no login)"
reset_router
run_router probe
check "reachable" fact_is router.reachable 1
check "model from the login page" fact_is router.model "RT-EXAMPLE Pro"
check "new challenge login detected" fact_is router.login_type v2
check "probe never logs in" not ev '/login_v2.cgi'

echo "-- no Keychain item"
reset_router
run_router survey
check "says no credentials" fact_is router.login no_credentials
check "no login attempt without credentials" not ev 'login_v2'
check "still reports the model" fact_is router.model "RT-EXAMPLE Pro"

echo "-- survey with the v2 login"
login_ready
run_router survey
check "login ok" fact_is router.login ok
check "login went through login_v2.cgi" ev '/login_v2.cgi'
check "model from nvram" fact_is router.model "RT-EXAMPLE Pro"
check "firmware string" fact_is router.fw 3.0.0.6.102_37526
check "stock firmware detected" fact_is router.fw_kind stock
check "firmware update flagged" fact_is router.fw_update 1
check "processor average over 4 cores" fact_is router.cpu_pct 88
check "busiest core" fact_is router.cpu_max_pct 95
check "memory" fact_is router.mem_pct 60
check "uptime" fact_is router.uptime_s 1036800
check "online clients" fact_is router.clients.total 3
check "wired clients" fact_is router.clients.wired 1
check "weak clients (signal only)" fact_is router.clients.weak 1
check "weak client uses its nickname" fact_is router.client.weak.1 "Kitchen phone|2.4|-78|26"
check "offline client ignored" not has_line 'Old-D'
check "control channels" fact_is router.wl1.channel 149
check "2.4 GHz control channel" fact_is router.wl0.channel 6
login_ready; ROUTER_SAMPLE_TEST=1 run_router survey
check "internet load read from the raw netdev block" has_line '^router.wan.rx_mbps	[1-9]'
check "device list readable: no plain-reader note" not has_line 'router.json_plain' 
check "radar in the last day" fact_is router.log.radar 1
check "WAN drop in the last day; the older one is left out" fact_is router.log.wan_drops 1
check "settings stored" fact_is router.nv.bwdpi_db_enable 1
check "logged out" ev LOGOUT
check "Wi-Fi password key never requested" not ev 'nvram_get wl0_wpa_psk'
check "password not leaked" no_leak
check "router pinned after the first login" grep -q '^url=http://192.168.1.1$' "$PIN"
check "pin holds the hardware address, normalised" grep -q '^mac=02:00:00:00:00:aa$' "$PIN"
check "pin file is private" [ "$(ls -l "$PIN" | cut -c1-10)" = "-rw-------" ]
check "hash and nonce not on a command line" not grep -q 'login_authorization' "$RT/argv"

echo "-- Merlin firmware"
login_ready
printf 'buildno\t388.8\nextendno\t4\n' >> "$RT/nvram.tsv"
run_router survey
check "Merlin detected" fact_is router.fw_kind merlin
check "Merlin firmware string" fact_is router.fw 3.0.0.6.388.8_4

echo "-- jq-less survey (python3, then plain reader)"
for r in python3 plain; do
  [ "$r" = python3 ] && ! command -v python3 >/dev/null && continue
  login_ready
  NETWORK_SKILL_JSON=$r run_router survey
  check "$r: firmware" fact_is router.fw 3.0.0.6.102_37526
  [ "$r" = python3 ] && check "$r: clients" fact_is router.clients.total 3
  check "$r: processor read without a JSON reader" fact_is router.cpu_pct 88
  [ "$r" = plain ] && check "plain: says the device list needs jq or python3" fact_is router.json_plain 1
done

echo "-- legacy login.cgi"
login_ready; echo legacy > "$RT/login_variant"
run_router survey
check "legacy login ok" fact_is router.login ok
check "legacy login used login.cgi" ev '/login.cgi'
check "password not on any command line" no_leak

echo "-- the login goes only to the pinned router"
login_ready; run_router survey
echo 02:00:00:00:00:bb > "$RT/arp_mac"; : > "$RT/events"
run_router survey
check "different hardware address: refused" fact_is router.login other_router
check "different hardware address: no login sent" not ev 'login_v2'
echo 02:00:00:00:00:aa > "$RT/arp_mac"; echo legacy > "$RT/login_variant"; : > "$RT/events"
run_router survey
check "downgrade to the old login: refused" fact_is router.login other_router
check "downgrade: no login sent" not ev '/login.cgi'
login_ready
URL_OVERRIDE=http://203.0.113.1 run_router survey
check "public address: refused" fact_is router.login not_private
check "public address: no login sent" not ev 'login_v2'
login_ready
printf '<html><title>Some page</title><form action="login_v2.cgi"></form></html>\n' > "$RT/login-page.html"
run_router survey
check "not an ASUS page: refused" fact_is router.login not_asus
check "not an ASUS page: no login sent" not ev 'login_v2'
login_ready; : > "$RT/arp_mac"
run_router survey
check "unknown hardware address: login not sent" fact_is router.login no_hwaddr
check "unknown hardware address: no pin written" [ ! -e "$PIN" ]
login_ready
URL_OVERRIDE=http://192.168.1.1:80@203.0.113.9 run_router survey
check "a user part in the address is refused" [ $? = 2 ]
check "a user part in the address: nothing sent" [ ! -s "$RT/events" ]
login_ready
run_router survey
check "curl ignores ~/.curlrc and proxies" sh -c "grep -q -- '-m ' '$RT/argv' && ! grep -- '-m ' '$RT/argv' | grep -qv '^-q --noproxy [*] '"
check "first login is reported for the owner to check" fact_is router.pinned_now 02:00:00:00:00:aa
run_router survey
check "only the first login reports the pin" not has_line pinned_now

echo "-- a timeout is not a refusal"
login_ready; touch "$RT/login_timeout"
run_router survey
check "timeout: reported as an error" fact_is router.login error
check "timeout: not recorded as refused" [ ! -e "$H/.local/state/network-skill/login-refused" ]
rm -f "$RT/login_timeout"
run_router survey
check "timeout: the next run logs in" fact_is router.login ok

echo "-- refused, locked, captcha: never a second attempt"
login_ready; touch "$RT/refuse"
run_router survey
check "refused login reported" fact_is router.login refused
run_router survey
check "next run does not try again" [ "$(count_ev '/login_v2.cgi')" = 1 ]
check "and says so" fact_is router.login refused
printf 'stamp-2' > "$RT/keychain"; rm -f "$RT/refuse"
run_router survey
check "a changed Keychain item is tried again" fact_is router.login ok
login_ready; echo locked > "$RT/login_variant"
run_router survey
check "lockout reported" fact_is router.login locked
check "no login while locked" not ev '/login_v2.cgi'
login_ready; echo captcha > "$RT/login_variant"
run_router survey
check "captcha reported" fact_is router.login captcha
check "no login while captcha is on" not ev '/login_v2.cgi'
login_ready; touch "$RT/down"
run_router survey
check "router down: unreachable" fact_is router.login unreachable

echo "-- read"
login_ready
run_router read qos_enable acs_dfs
check "read prints values" fact_is acs_dfs 1
check "read adds the model" fact_is odmpid "RT-EXAMPLE Pro"
run_router read wl0_wpa_psk
check "secrets are never read" [ $? = 2 ]
run_router read wgs1_priv
check "only settings the skill uses can be read" [ $? = 2 ]
check "nothing read for a refused key" not ev 'nvram_get(wgs1_priv)\|nvram_get wgs1_priv' 

echo "-- apply"
login_ready
printf 'set\tbwdpi_db_enable\t1\t0\nsvc\trestart_wrs\nsvc\trestart_firewall\n' > "$FAKE/plan"
run_router apply "$FAKE/plan" "$H/b1.json"
check "apply without --yes refuses" [ $? = 2 ]
check "nothing applied without --yes" not ev APPLY
run_router apply "$FAKE/plan" "$H/b1.json" --yes
check "apply exit 0" [ $? = 0 ]
check "backup written (tsv)" [ -s "$H/b1.tsv" ]
check "backup written (json)" [ -s "$H/b1.json" ]
check "backup is private" [ "$(ls -l "$H/b1.tsv" | cut -c1-10)" = "-rw-------" ]
check "backup holds the old value" grep -q "^bwdpi_db_enable	1$" "$H/b1.tsv"
check "backup holds the services" grep -q "^#services	restart_wrs;restart_firewall$" "$H/b1.tsv"
check "backup holds the model" grep -q "^#model	RT-EXAMPLE Pro$" "$H/b1.tsv"
if command -v jq >/dev/null; then check "json backup is valid" sh -c "jq -e .values.bwdpi_db_enable '$H/b1.json' >/dev/null"; fi
check "backup read before the change" sh -c "awk '/nvram_get bwdpi_db_enable/ && !r {r=NR} /APPLY/ && !a {a=NR} END{exit !(r && a && r < a)}' '$RT/events'"
check "services sent" ev 'APPLY rc_service=restart_wrs;restart_firewall'
check "value changed on the router" grep -q "^bwdpi_db_enable	0" "$RT/nvram.tsv"
check "change verified" has_line '^CHANGED	bwdpi_db_enable	1	0'
check "logged out after apply" ev LOGOUT
check "no password in the backup or logs" no_leak

login_ready; touch "$RT/ignore_apply"
run_router apply "$FAKE/plan" "$H/b2.json" --yes
check "router ignoring a change: exit 7" [ $? = 7 ]
check "router ignoring a change is reported" has_line '^NOT_CHANGED	bwdpi_db_enable'

echo "-- empty values"
login_ready
printf 'set\twan0_dns1_x\t\t1.1.1.1\nset\twan0_dnsenable_x\t1\t0\nsvc\trestart_wan_if_0\n' > "$FAKE/plan"
run_router apply "$FAKE/plan" "$H/b6.json" --yes
check "an empty old value is accepted" [ $? = 0 ]
check "empty old value: new value set" grep -q "^wan0_dns1_x	1.1.1.1$" "$RT/nvram.tsv"
check "empty old value: backed up as empty" grep -q "^wan0_dns1_x	$" "$H/b6.tsv"
login_ready
printf 'wan0_dns1_x\t1.1.1.1\n' >> "$RT/nvram.tsv"
printf 'set\twan0_dns1_x\t1.1.1.1\t\n' > "$FAKE/plan"
run_router apply "$FAKE/plan" "$H/b7.json" --yes
check "restoring an empty value works" [ $? = 0 ]
check "empty value restored" sh -c "awk -F'\t' '\$1==\"wan0_dns1_x\"{v=\$2} END{exit v!=\"\"}' '$RT/nvram.tsv'"
login_ready
printf 'wan0_dns1_x\t1.1.1.1\n' >> "$RT/nvram.tsv"
printf 'set\twan0_dns1_x\t\t1.1.1.1\n' > "$FAKE/plan"
run_router apply "$FAKE/plan" "$H/b8.json" --yes
check "empty expected old but a live value: refused" [ $? = 6 ]

echo "-- apply refuses when the router changed since the dry run"
login_ready
printf 'set\tbwdpi_db_enable\t0\t1\n' > "$FAKE/plan"
run_router apply "$FAKE/plan" "$H/b4.json" --yes
check "stale value: exit 6" [ $? = 6 ]
check "stale value: nothing applied" not ev APPLY
check "stale value: no backup" [ ! -e "$H/b4.tsv" ]

echo "-- apply refuses anything off the allow-lists"
login_ready
for line in 'set	wl0_ssid	x	NewName' 'set	wl0_wpa_psk	x	y' 'set	misc_http_x	0	1' 'set	http_passwd	x	y' 'svc	restart_httpd' 'set	qos_obw	0	1;reboot' 'set	qos_obw	0	1 2' 'set	qos obw	0	1'; do
  printf '%s\n' "$line" > "$FAKE/plan"
  run_router apply "$FAKE/plan" "$H/bx.json" --yes
  check "refused: $line" [ $? = 2 ]
done
printf 'set\twrs_protect_enable\t1\t0\n' > "$FAKE/plan"
run_router apply "$FAKE/plan" "$H/bx.json" --yes
check "security switch needs --allow-security" [ $? = 2 ]
printf 'set\tbwdpi_db_enable\t1\t0\nsvc\treboot\n' > "$FAKE/plan"
run_router apply "$FAKE/plan" "$H/bx.json" --yes
check "a restart with a setting change is refused" [ $? = 2 ]
check "no login for a refused plan" not ev '/login_v2.cgi'
printf 'set\twrs_protect_enable\t1\t0\n' > "$FAKE/plan"
check "no backup for a refused plan" [ ! -e "$H/bx.tsv" ]
run_router apply "$FAKE/plan" "$H/b5.json" --yes --allow-security
check "security switch with --allow-security" grep -q "^wrs_protect_enable	0" "$RT/nvram.tsv"

echo "-- apply stops when the backup cannot be written"
login_ready
printf 'set\tbwdpi_db_enable\t1\t0\n' > "$FAKE/plan"
mkdir -p "$H/ro"; chmod 500 "$H/ro"
run_router apply "$FAKE/plan" "$H/ro/sub/b.json" --yes
check "unwritable backup: refused" [ $? = 4 ]
check "unwritable backup: nothing applied" not ev APPLY
chmod 700 "$H/ro"

echo "-- reboot"
login_ready
printf 'svc\treboot\n' > "$FAKE/plan"
run_router apply "$FAKE/plan" "$H/b3.json" --yes
check "reboot sent" ev 'APPLY rc_service=reboot'
check "reboot reported" has_line REBOOTING
check "reboot writes no backup" [ ! -e "$H/b3.tsv" ]

finish
