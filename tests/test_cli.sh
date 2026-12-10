#!/usr/bin/env bash
# network.sh end to end, with fake Mac tools and a fake router.
. "$(dirname "$0")/helpers.sh"
install_router_shims
install_mac_shims
reset_router
ev() { grep -q -- "$1" "$RT/events"; }
code() { awk '/^Confirmation code:/ {print $3}' "$OUT/last"; }
login_ready() { reset_router; printf 'stamp-1' > "$RT/keychain"; }
STATE="$H/.local/state/network-skill"
BACK="$H/.config/network-skill/backups"
mkdir -p "$H/.config/network-skill"
printf '# the router\nROUTER_URL="http://192.168.1.1"  # web page\n' > "$H/.config/network-skill/config"

echo "-- check without a router login"
run_net check
check "check exits 0" [ $? = 0 ]
check "headline: the busy app in the fixture" has_line 'mainly because an app on this Mac is using the network heavily'
check "the app is named with its rate" has_line 'Sync Agent moved 100 Mbps'
check "Wi-Fi line" has_line 'Wi-Fi at this Mac: 5 GHz channel 149, 80 MHz'
check "router ping line" has_line 'Ping to the router: 4.2 ms'
check "login help shown" has_line 'security add-generic-password -s asus-router'
check "warns about the router session" grep -q 'one admin login at a time' "$OUT/last.err"
check "no load test in check" [ ! -s "$FAKE/mac/nq.calls" ]
check "last check saved privately" [ "$(ls -l "$STATE/last.tsv" | cut -c1-10)" = "-rw-------" ]
check "no network names in saved facts" not grep -q 'HomeNet\|Neighbour' "$STATE/last.tsv"
run_net --json
check "a flag alone means check" [ $? = 0 ]

echo "-- fix without a router login"
run_net fix
check "fix explains the missing login" has_line 'router login is not available'
check "fix changes nothing" not ev APPLY
check "no code without a plan" not has_line 'Confirmation code'

echo "-- deep with the router"
login_ready
run_net deep
check "deep exits 0" [ $? = 0 ]
check "load test ran once" [ "$(wc -l < "$FAKE/mac/nq.calls" | tr -d ' ')" = 1 ]
check "warns about the load test" grep -q '20-second load test' "$OUT/last.err"
check "headline names a measured cause" has_line 'Your network is slow mainly because'
check "bufferbloat listed" has_line 'bufferbloat'
check "busy router processor is a risk" has_line "router's processor is very busy"
check "risk section" has_line 'Could also matter'
check "speed line" has_line 'Speed: 173 Mbps down, 109 Mbps up'
check "router line" has_line 'Router: RT-EXAMPLE Pro, firmware 3.0.0.6.102_37526 (stock), up 12 days'
check "fixes listed, nothing changed" has_line 'Router fixes (nothing has been changed)'
check "QoS held back while the processor is busy" has_line "Cannot apply yet: the router's processor is already busy"
check "logged out" ev LOGOUT
check "deep changed nothing" not ev APPLY
check "no empty values in the router line" not has_line 'processor % busy\|memory %;' 
check "password not leaked" no_leak

echo "-- deep --json"
login_ready; : > "$FAKE/mac/nq.calls"
run_net deep --json
if command -v jq >/dev/null; then
  check "valid JSON" sh -c "jq -e . '$OUT/last' >/dev/null"
  check "findings ranked" sh -c "jq -e '.findings[0].score >= .findings[1].score' '$OUT/last' >/dev/null"
  check "findings have a kind" sh -c "jq -e '[.findings[].kind] | all(. == \"symptom\" or . == \"risk\")' '$OUT/last' >/dev/null"
  check "headline set" sh -c "jq -e '.headline | length > 0' '$OUT/last' >/dev/null"
  check "changes listed" sh -c "jq -e '[.changes[] | select(.key == \"bwdpi_db_enable\")] | length == 1' '$OUT/last' >/dev/null"
fi

echo "-- fix dry run reuses the last check"
login_ready
run_net fix
check "dry run header" has_line 'dry run: nothing has been changed'
check "Traffic Analyzer change shown" has_line 'bwdpi_db_enable: 1 -> 0'
check "DFS change shown" has_line 'acs_dfs: 1 -> 0'
check "QoS not offered while blocked" not has_line 'Ready to apply: .*qos-adaptive'
check "AiProtection not in the default set" not has_line 'wrs_protect_enable'
check "reboot not in the default set" not has_line '^  reboot'
check "confirmation code printed" sh -c "awk '/^Confirmation code:/ {print \$3}' '$OUT/last' | grep -Eq '^[0-9a-f]{8}$'"
check "apply command printed" has_line 'network.sh fix --apply --confirm '
check "plan saved privately" [ "$(ls -l "$STATE/pending-plan.tsv" | cut -c1-10)" = "-rw-------" ]
check "dry run did not log in" not ev '/login_v2.cgi'
check "dry run changed nothing" not ev APPLY

echo "-- apply needs the code from the dry run"
run_net fix --apply
check "--apply without a code exits 2" [ $? = 2 ]
run_net fix --apply --confirm 00000000
check "wrong code exits 2" [ $? = 2 ]
run_net fix --apply --yes
check "--yes is not accepted" [ $? = 2 ]
check "nothing applied" not ev APPLY
run_net fix --only wl0-ssid
check "unknown fix refused" [ $? = 2 ]

echo "-- apply refuses when the router changed since the dry run"
login_ready
run_net fix --only traffic-analyzer-off; C=$(code)
sed 's/^bwdpi_db_enable	1/bwdpi_db_enable	0/' "$RT/nvram.tsv" > "$RT/n2" && mv "$RT/n2" "$RT/nvram.tsv"
run_net fix --apply --confirm "$C"
check "stale value: exit 6" [ $? = 6 ]
check "stale value: says nothing changed" has_line 'Nothing was changed'
check "stale value: nothing sent" not ev APPLY
check "stale value: no undo command for a backup that was never made" not has_line 'To undo later'
run_net fix --apply --confirm "$C"
check "a code works once" [ $? = 2 ]

echo "-- apply"
login_ready
run_net fix --only traffic-analyzer-off; C=$(code); : > "$FAKE/mac/nq.calls"
run_net fix --apply --confirm "$C"
check "apply exits 0" [ $? = 0 ]
check "only the shown setting sent" sh -c "[ \"\$(grep '^SET' '$RT/events' | cut -d= -f1 | sort | paste -sd, -)\" = 'SET bwdpi_db_enable' ]"
check "Traffic Analyzer off at the router" grep -q "^bwdpi_db_enable	0" "$RT/nvram.tsv"
check "change verified" has_line '^CHANGED	bwdpi_db_enable	1	0'
check "backup written" sh -c "ls '$BACK'/*.tsv >/dev/null 2>&1"
check "backup names the fix" sh -c "grep -q '^#fixes	traffic-analyzer-off' '$BACK'/*.tsv"
check "undo command printed before sending" has_line 'To undo later: network.sh rollback .*\.tsv'
check "measured again" has_line 'Before -> after'
check "no load test after apply without --deep-after" [ ! -s "$FAKE/mac/nq.calls" ]
check "password not leaked" no_leak

echo "-- QoS when the router has room"
login_ready; touch "$RT/cpu_idle"
run_net deep
run_net fix --only qos-adaptive; C=$(code)
check "QoS dry run" has_line 'qos_enable: 0 -> 1'
check "download limit is 90% of the measured speed" has_line 'qos_ibw: .* -> 155340'
run_net fix --apply --confirm "$C"
check "QoS apply exits 0" [ $? = 0 ]
check "QoS on at the router" grep -q "^qos_enable	1" "$RT/nvram.tsv"
check "QoS restarts sent" ev 'APPLY rc_service=restart_qos;restart_firewall'

echo "-- Wi-Fi restart is announced"
login_ready
run_net deep
run_net fix --only no-dfs; C=$(code)
run_net fix --apply --confirm "$C"
check "Wi-Fi restart warning" has_line 'The Wi-Fi restarts now'
check "recovery note" has_line 'connect with a cable'

echo "-- named-only fixes"
login_ready
run_net fix --only reboot,traffic-analyzer-off
check "reboot with other fixes refused" [ $? = 2 ]
check "nothing applied" not ev APPLY

echo "-- rollback"
B=$(ls -1t "$BACK"/*.tsv | tail -1)
run_net rollback
check "backups listed" has_line 'traffic-analyzer-off'
login_ready
printf 'bwdpi_db_enable\t0\n' >> "$RT/nvram.tsv"
run_net rollback "$B"
check "rollback dry run shows live -> backup" has_line 'bwdpi_db_enable: 0 -> 1'
check "rollback dry run changed nothing" not ev APPLY
C=$(code)
run_net rollback --apply
check "rollback --apply without a code exits 2" [ $? = 2 ]
run_net rollback --apply --confirm "$C"
check "rollback restored" grep -q "^bwdpi_db_enable	1" "$RT/nvram.tsv"
check "rollback took its own backup" [ "$(ls "$BACK"/*.tsv | wc -l | tr -d ' ')" -ge 4 ]
run_net fix --apply --confirm "$C"
check "a rollback code is not a fix code" [ $? = 2 ]

echo "-- watch"
run_net watch --minutes 2 --every 1
check "watch exits 0" [ $? = 0 ]
check "watch summary" has_line 'Watch summary: 2 windows'
check "quiet window" has_line 'No slow or lossy moments'
cp "$FIX/ping-mac-loss.txt" "$FAKE/mac/ping.internet"
run_net watch --minutes 1 --every 1
check "lossy windows listed" has_line 'internet loss 15%'

echo "-- bad input"
run_net nonsense
check "unknown command exits 2" [ $? = 2 ]
run_net watch --minutes x
check "bad --minutes exits 2" [ $? = 2 ]
run_net --version
check "version" has_line 'network-skill 0.1.0'

finish
