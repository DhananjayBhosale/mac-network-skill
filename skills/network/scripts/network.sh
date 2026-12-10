#!/usr/bin/env bash
# network.sh - find out why the home network is slow, and fix it with a yes.
#
# Usage: network.sh check   [--json] [--no-router]   quick, read-only (about 30 s)
#        network.sh deep    [--json] [--no-router]   adds a 20-second load test
#        network.sh fix     [--only ID,ID]           dry run: each router setting, old -> new,
#                                                    and a confirmation code
#        network.sh fix --apply --confirm CODE [--deep-after]
#                                                    apply exactly the plan that dry run showed
#        network.sh rollback                         list backups
#        network.sh rollback BACKUP                  dry run of a restore, with a code
#        network.sh rollback --apply --confirm CODE  restore
#        network.sh watch   [--minutes 60] [--every 5]
#                                                    ping all the time; summarise bad moments
#        network.sh --version
#
# Nothing on the router changes without --apply and the code from the dry run.
# Before a change, the current values are saved to
# ~/.config/network-skill/backups/<time>.tsv (and .json).
# Settings file (optional): ~/.config/network-skill/config with lines
# ROUTER_URL=http://192.168.50.1 (the ASUS default address), ROUTER_USER=admin, PLAN_DOWN_MBPS=300, PLAN_UP_MBPS=100.

set -u
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=lib.sh
. "$SCRIPT_DIR/lib.sh"

case "${HOME:-}" in /?*) ;; *) die "network.sh: HOME is not set to an absolute path" ;; esac
set_paths; load_config
[ "$(id -u)" = 0 ] && die "network.sh: do not run this as root"

CMD=check
case "${1:-}" in ''|-*) ;; *) CMD=$1; shift ;; esac
JSON=0; ROUTER=1; ONLY=""; APPLY=0; CONFIRM=""; DEEP_AFTER=0; MINUTES=60; EVERY=5; BACKUP=""
need_arg() { [ $# -ge 2 ] && [ -n "$2" ] || die "network.sh: $1 needs a value"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --json) JSON=1; shift ;;
    --no-router) ROUTER=0; shift ;;
    --only) need_arg "$@"; ONLY=$2; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --confirm) need_arg "$@"; CONFIRM=$2; shift 2 ;;
    --yes) die "network.sh: use --confirm CODE, with the code the dry run printed" ;;
    --deep-after) DEEP_AFTER=1; shift ;;
    --minutes) need_arg "$@"; MINUTES=$2; shift 2 ;;
    --every) need_arg "$@"; EVERY=$2; shift 2 ;;
    --version) CMD=version; shift ;;
    -h|--help) CMD=help; shift ;;
    -*) die "network.sh: unknown option: $1" ;;
    *) { [ "$CMD" = rollback ] && [ -z "$BACKUP" ]; } || die "network.sh: unexpected argument: $1"; BACKUP=$1; shift ;;
  esac
done

W=$(mktemp -d "${TMPDIR:-/tmp}/network-skill.XXXXXX") || exit 1
trap 'rm -rf "$W"' EXIT
trap 'exit 130' INT TERM
note() { printf '%s\n' "$*" >&2; }
LAST="$STATE_DIR/last.tsv"
PENDING="$STATE_DIR/pending-plan.tsv"

private_dir() { mkdir -p "$1" && chmod 700 "$1"; }
save_last() {
  private_dir "$STATE_DIR" || return 0
  cp "$1" "$LAST.tmp" 2>/dev/null && chmod 600 "$LAST.tmp" && mv "$LAST.tmp" "$LAST"
}
sha8() { if have shasum; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -c1-8; }

# collect MODE OUT - run every check and write the facts to OUT.
collect() {
  _mode=$1; _out=$2; : > "$_out"
  FACTS=$_out
  fact meta.mode "$_mode"
  fact meta.time "$(date '+%Y-%m-%d %H:%M')"
  fact meta.version "$NETWORK_SKILL_VERSION"
  is_num "${PLAN_DOWN_MBPS:-}" && fact plan.down "$PLAN_DOWN_MBPS"
  is_num "${PLAN_UP_MBPS:-}" && fact plan.up "$PLAN_UP_MBPS"
  if [ "$ROUTER" = 1 ]; then
    note "Reading the router. ASUS allows one admin login at a time, so this may sign you out of the router's web page."
    bash "$SCRIPT_DIR/router.sh" survey >> "$_out" 2>/dev/null || fact router.login unreachable
  else
    fact router.login skipped
  fi
  if [ "$_mode" = deep ]; then
    note "Checking this Mac, then a 20-second load test (everyone's internet is slower while it runs)..."
    bash "$SCRIPT_DIR/mac.sh" --deep >> "$_out"
  else
    note "Checking this Mac..."
    bash "$SCRIPT_DIR/mac.sh" >> "$_out"
  fi
}

diagnose() { awk -F'\t' -f "$SCRIPT_DIR/diagnose.awk" "$1"; }

# ---------------------------------------------------------------- report
measured() { # FACTS
  awk -F'\t' '{ f[$1] = $2 }
  function has(k) { return (k in f) && f[k] != "" }
  function r(x, d) { return sprintf("%." d "f", x) }
  END {
    if (f["wifi.connected"] == "1")
      printf "  Wi-Fi at this Mac: %s GHz channel %s, %s MHz, %s; signal %s dBm, %s dB above the noise; link %s Mbps\n", f["wifi.band"], f["wifi.channel"], f["wifi.width"], f["wifi.phy"], f["wifi.rssi"], f["wifi.snr"], f["wifi.rate"]
    else if (f["mac.iface_kind"] == "wired") print "  This Mac is on a wired connection (" f["mac.iface"] ")"
    if (f["router.login"] == "ok") {
      up = has("router.uptime_s") ? sprintf(", up %d days", f["router.uptime_s"] / 86400) : ""
      load = (has("router.cpu_pct") ? "; processor " f["router.cpu_pct"] "% busy" : "") (has("router.mem_pct") ? ", memory " f["router.mem_pct"] "%" : "") (has("router.clients.total") ? "; " f["router.clients.total"] " devices online" : "")
      printf "  Router: %s, firmware %s (%s)%s%s\n", f["router.model"], f["router.fw"], f["router.fw_kind"], up, load
    } else if (has("router.model")) printf "  Router: %s (not logged in)\n", f["router.model"]
    if (has("ping.router.avg")) printf "  Ping to the router: %s ms, varies by %s ms, %s%% lost\n", r(f["ping.router.avg"], 1), r(f["ping.router.jitter"], 1), f["ping.router.loss"]
    if (has("ping.cf.avg")) printf "  Ping to the internet: %s ms (1.1.1.1), %s ms (8.8.8.8), %s%% / %s%% lost\n", r(f["ping.cf.avg"], 1), r(f["ping.gg.avg"], 1), f["ping.cf.loss"], f["ping.gg.loss"]
    if (has("dns.system.ms")) printf "  DNS lookups: %s ms through %s, %s ms through 1.1.1.1\n", f["dns.system.ms"], (f["dns.system.via_router"] == "1" ? "the router" : "your DNS server"), (has("dns.cf.ms") ? f["dns.cf.ms"] : "no answer")
    if (f["nq.ok"] == "1") printf "  Speed: %s Mbps down, %s Mbps up; latency %s ms idle, %s ms when the line is busy\n", r(f["nq.dl"], 0), r(f["nq.ul"], 0), f["nq.idle_ms"], f["nq.loaded_ms"]
    if (has("series.router.loss")) printf "  30-second ping series: %s%% lost to the router (worst %s ms), %s%% to the internet (worst %s ms)\n", f["series.router.loss"], r(f["series.router.max"], 0), f["series.cf.loss"], r(f["series.cf.max"], 0)
  }' "$1"
}

# ranked FINDINGS - F lines sorted by score, highest first.
ranked() { awk -F'\t' '$1 == "F"' "$1" | sort -t"$TAB" -k2,2nr; }

report_text() { # FACTS FINDINGS
  echo "Network check, $(get meta.time "$1") ($(get meta.mode "$1"), read-only)"
  echo
  ranked "$2" > "$W/ranked"
  awk -F'\t' '
  { n++; sc[n] = $2; kind[n] = $4; ti[n] = $5 }
  END {
    head = 0
    for (i = 1; i <= n; i++) if (kind[i] == "symptom" && sc[i] >= 30) { head = i; break }
    if (head) {
      print "Your network is slow mainly because " ti[head] "."
      also = ""; k = 0
      for (i = 1; i <= n; i++) if (i != head && kind[i] == "symptom" && sc[i] >= 30 && k < 2) { also = also (k ? "; " : "") ti[i]; k++ }
      if (also != "") print "Also measured: " also "."
    } else {
      print "No slowdown was measured during this check."
      risk = ""; k = 0
      for (i = 1; i <= n; i++) if (kind[i] == "risk" && sc[i] >= 30 && k < 3) { risk = risk (k ? "; " : "") ti[i]; k++ }
      if (risk != "") print "Things that can make it slow at other times: " risk "."
      else print "If it feels slow at certain times, run the watch mode, or the deep check while it is slow."
    }
  }' "$W/ranked"
  echo
  echo "What was measured"
  measured "$1"
  awk -F'\t' -v ranked="$W/ranked" '
  function cap(s) { return toupper(substr(s, 1, 1)) substr(s, 2) }
  function strength(s) { return s >= 60 ? "strong" : (s >= 30 ? "likely" : "small") }
  function show(i) { printf "  %d. [%s] %s\n     Evidence: %s\n     What helps: %s\n", ++shown, strength(sc[i]), cap(ti[i]), ev[i], ad[i]
                     if (fx[i] != "") printf "     Router fix: %s\n", fx[i] }
  BEGIN { while ((getline l < ranked) > 0) { split(l, a, "\t"); n++; sc[n] = a[2]; kind[n] = a[4]; ti[n] = a[5]; ev[n] = a[6]; fx[n] = a[7]; ad[n] = a[8] } }
  $1 == "OK" { okn++; oks[okn] = $2 }
  $1 == "NC" { ncn++; ncs[ncn] = $2 }
  $1 == "X" { xn++; xid[xn] = $2; xnamed[xn] = $3; xready[xn] = $4; xti[xn] = $5; xg[xn] = $6; xr[xn] = $7; xd[xn] = $8 }
  END {
    k = 0
    for (i = 1; i <= n; i++) if (kind[i] == "symptom" && sc[i] >= 30) { if (!k++) { print ""; print "Causes, most likely first" } show(i) }
    k = 0
    for (i = 1; i <= n; i++) if (kind[i] == "risk" && sc[i] >= 30) { if (!k++) { print ""; print "Could also matter (not measured as slow right now)" } show(i) }
    k = 0
    for (i = 1; i <= n; i++) if (sc[i] < 30) { if (!k++) { print ""; print "Small things" } printf "  - %s. %s %s\n", cap(ti[i]), ev[i], ad[i] }
    if (okn) { print ""; print "Checked and fine"; for (i = 1; i <= okn; i++) print "  - " oks[i] }
    if (ncn) { print ""; print "Not checked"; for (i = 1; i <= ncn; i++) print "  - " ncs[i] }
    if (xn) {
      print ""; print "Router fixes (nothing has been changed)"
      for (i = 1; i <= xn; i++) {
        printf "  %s: %s%s\n", xid[i], xti[i], (xnamed[i] == "1" ? " [only if you name it]" : "")
        printf "     Gain: %s.\n     Risk: %s.\n     Interruption: %s.\n", xg[i], xr[i], xd[i]
        if (xready[i] != "yes") printf "     Cannot apply yet: %s.\n", xready[i]
      }
      print ""; print "Next: \"network.sh fix\" shows each router setting, old value -> new value. It changes nothing."
    }
  }' "$2"
}

report_json() { # FACTS FINDINGS
  ranked "$2" | cut -f2- > "$W/jf"
  awk -F'\t' '$1=="OK"{print $2}' "$2" > "$W/jok"
  awk -F'\t' '$1=="NC"{print $2}' "$2" > "$W/jnc"
  awk -F'\t' '$1=="X"' "$2" | cut -f2- > "$W/jx"
  awk -F'\t' '$1=="P"' "$2" | cut -f2- > "$W/jp"
  _head=$(awk -F'\t' '$3 == "symptom" && $1 >= 30 {print $4; exit}' "$W/jf")
  printf '{"schema":1,"tool":"network-skill","version":%s,"mode":%s,"time":%s,"headline":%s,' \
    "$(json_str "$NETWORK_SKILL_VERSION")" "$(json_str "$(get meta.mode "$1")")" "$(json_str "$(get meta.time "$1")")" "$(json_str "$_head")"
  printf '"findings":%s,' "$(json_array "$W/jf" "score:n id:s kind:s title:s evidence:s fixes:s advice:s")"
  printf '"fine":%s,"not_checked":%s,' "$(json_array "$W/jok" "text:s")" "$(json_array "$W/jnc" "text:s")"
  printf '"fixes":%s,"changes":%s,' "$(json_array "$W/jx" "id:s named_only:n ready:s title:s gain:s risk:s interruption:s")" \
    "$(json_array "$W/jp" "fix:s key:s old:s new:s")"
  printf '"facts":%s}\n' "$(json_object "$1")"
}

do_check() { # MODE
  collect "$1" "$W/facts"
  save_last "$W/facts"
  diagnose "$W/facts" > "$W/findings"
  if [ "$JSON" = 1 ]; then report_json "$W/facts" "$W/findings"; else report_text "$W/facts" "$W/findings"; fi
}

# ------------------------------------------------------- pending plans
# The dry run saves the plan it shows. Apply sends that saved plan and nothing
# else, and only with the code printed next to it, so the yes covers exactly
# what was shown.
save_pending() { # KIND IDS PLANFILE [EXTRA HEADER LINES FILE]
  private_dir "$STATE_DIR" || die "network.sh: cannot write $STATE_DIR"
  { printf '#kind\t%s\n#ids\t%s\n#created\t%s\n' "$1" "$2" "$(date +%s)"; [ -n "${4:-}" ] && cat "$4"; cat "$3"; } > "$PENDING.tmp"
  chmod 600 "$PENDING.tmp" && mv "$PENDING.tmp" "$PENDING"
  PENDING_CODE=$(sha8 "$PENDING")
}
load_pending() { # KIND - check the code and age, then split the plan into $W/plan
  [ -n "$CONFIRM" ] || die "network.sh: --apply needs --confirm CODE, the code the dry run printed"
  [ -f "$PENDING" ] || die "network.sh: no dry run to apply; run the dry run first"
  [ "$(sha8 "$PENDING")" = "$CONFIRM" ] || die "network.sh: the code does not match the last dry run; run the dry run again and show it"
  [ "$(get '#kind' "$PENDING")" = "$1" ] || die "network.sh: the last dry run was not a $1"
  _age=$(( $(date +%s) - $(get '#created' "$PENDING") ))
  [ "$_age" -le 1800 ] || die "network.sh: the dry run is more than 30 minutes old; run it again"
  grep -v '^#' "$PENDING" > "$W/plan"
  PLAN_IDS=$(get '#ids' "$PENDING")
}
show_plan_lines() { # PLAN
  awk -F'\t' '$1 == "set" { printf "     %s: %s -> %s\n", $2, ($3 == "" ? "(empty)" : $3), ($4 == "" ? "(empty)" : $4) }
              $1 == "svc" { s = s (s == "" ? "" : ", ") $2 } END { if (s != "") printf "     Restarts: %s\n", s }' "$1"
}

# ------------------------------------------------------------------- fix
fresh_last() { # true when the last check is under 30 minutes old and logged in to the router
  [ -f "$LAST" ] || return 1
  [ -n "$(find "$LAST" -mmin -30 2>/dev/null)" ] || return 1
  [ "$(get router.login "$LAST")" = ok ]
}

do_fix() {
  if [ "$APPLY" = 1 ]; then
    load_pending fix
    apply_and_remeasure "$W/plan" "$PLAN_IDS"
    return
  fi
  if fresh_last; then
    cp "$LAST" "$W/facts"
    note "Using the check from $(get meta.time "$W/facts")."
  else
    [ "$ROUTER" = 1 ] || die "network.sh: fix needs the router; drop --no-router"
    collect check "$W/facts"; save_last "$W/facts"
  fi
  [ "$(get router.login "$W/facts")" = ok ] || {
    echo "The router login is not available ($(get router.login "$W/facts")), so no router setting can be read or changed."
    echo "Save it once in Terminal: security add-generic-password -s asus-router -a <admin-username> -w"
    return 1
  }
  diagnose "$W/facts" > "$W/findings"
  # A fix counts only if it changes a setting (a restart changes none, but is a fix).
  awk -F'\t' -v only=",$ONLY," '
    $1 == "P" { has[$2] = 1 }
    $1 == "X" { x[++n] = $2; named[$2] = $3; ready[$2] = $4 }
    END { for (i = 1; i <= n; i++) { id = x[i]; h = (has[id] || id == "reboot") ? 1 : 0
            if (only != ",,") { if (index(only, "," id ",")) print id "\t" ready[id] "\t" h }
            else if (named[id] == "0" && h) print id "\t" ready[id] "\t" h } }' "$W/findings" > "$W/chosen"
  if [ -n "$ONLY" ]; then
    for _id in $(printf '%s' "$ONLY" | tr ',' ' '); do
      grep -q "^$_id$TAB" "$W/chosen" || die "network.sh: $_id is not a fix for what the last check found (see the report)"
    done
  fi
  if [ ! -s "$W/chosen" ]; then echo "No router change would help with what the last check found."; return 0; fi
  _ids=$(awk -F'\t' '$2 == "yes" && $3 == 1 {print $1}' "$W/chosen" | paste -sd, -)
  case ",$_ids," in *,reboot,*) [ "$_ids" = reboot ] || die "network.sh: a restart is applied on its own; choose it with --only reboot" ;; esac

  echo "Router changes (dry run: nothing has been changed)"
  while IFS="$TAB" read -r _id _ready _has; do
    awk -F'\t' -v id="$_id" '$1 == "X" && $2 == id { printf "\n  %s: %s\n     Interruption: %s.\n     Gain: %s.\n     Risk: %s.\n", $2, $5, $8, $6, $7 }' "$W/findings"
    awk -F'\t' -v id="$_id" '$1 == "P" && $2 == id { print "set\t" $3 "\t" $4 "\t" $5 } $1 == "S" && $2 == id { print "svc\t" $3 }' "$W/findings" > "$W/one"
    show_plan_lines "$W/one"
    [ "$_ready" = yes ] || echo "     Cannot apply: $_ready."
    [ "$_has" = 1 ] || echo "     Nothing to change: already set."
  done < "$W/chosen"
  echo
  [ -n "$_ids" ] || { echo "Nothing here can be applied yet."; rm -f "$PENDING"; return 0; }
  awk -F'\t' -v ids=",$_ids," '
    ($1 == "P") && index(ids, "," $2 ",") { print "set\t" $3 "\t" $4 "\t" $5 }
    ($1 == "S") && index(ids, "," $2 ",") && !seen[$3]++ { print "svc\t" $3 }' "$W/findings" > "$W/plan"
  save_pending fix "$_ids" "$W/plan"
  echo "Ready to apply: $_ids"
  echo "Confirmation code: $PENDING_CODE"
  echo "After the owner says yes: network.sh fix --apply --confirm $PENDING_CODE"
}

apply_and_remeasure() { # PLAN IDS
  _stamp=$(date '+%Y%m%d-%H%M%S')
  _backup="$BACKUP_DIR/$_stamp.json"; _i=1
  while [ -e "$_backup" ]; do _backup="$BACKUP_DIR/$_stamp-$_i.json"; _i=$((_i + 1)); done
  _sec=""; case ",$2," in *,aiprotection-off,*) _sec=--allow-security ;; esac
  _undo="network.sh rollback ${_backup%.json}.tsv"
  if grep -q '^set' "$1"; then echo "The current values are saved first, to ${_backup%.json}.tsv; nothing is sent if that fails."; fi
  if grep -q 'restart_wireless' "$1"; then
    echo "The Wi-Fi restarts now. This Mac drops off the network for up to a minute."
    echo "If the Wi-Fi does not come back, connect with a cable (or to 2.4 GHz) and run: $_undo"
  fi
  # shellcheck disable=SC2086 # _sec is empty or one flag
  NETWORK_FIXES=$2 bash "$SCRIPT_DIR/router.sh" apply "$1" "$_backup" --yes $_sec | tee "$W/applied"
  _rc=${PIPESTATUS[0]}
  rm -f "$PENDING"
  grep -q '^BACKUP' "$W/applied" && echo "To undo later: $_undo (a dry run with its own code)."
  case "$_rc" in
    0) ;;
    7) echo "The change was sent, but not every setting could be confirmed (see above)." ;;
    130) echo "Stopped. The router may have received the change; run the check to see its state."; return "$_rc" ;;
    *) if grep -q '^SENT' "$W/applied"; then echo "Stopped after sending (exit $_rc); run the check to see the router's state."
       else echo "Nothing was changed (exit $_rc)."; fi
       return "$_rc" ;;
  esac
  grep -q '^REBOOTING' "$W/applied" && { echo "The router is restarting; check again in 3 minutes."; return 0; }
  # Wait for this Mac to reach the router again, then measure.
  _i=0
  while [ "$_i" -lt 12 ]; do
    _gw=""
    if [ "$IS_MAC" = 1 ]; then _gw=$(route -n get default 2>/dev/null | awk '/gateway:/{print $2; exit}'); fi
    { [ -z "$_gw" ] || ping -c 1 -t 2 "$_gw" >/dev/null 2>&1; } && break
    sleep 5; _i=$((_i + 1))
  done
  echo
  echo "Measuring again..."
  _mode=check; [ "$DEEP_AFTER" = 1 ] && _mode=deep
  if [ -f "$LAST" ]; then cp "$LAST" "$W/before"; else : > "$W/before"; fi
  collect "$_mode" "$W/after"
  save_last "$W/after"
  before_after "$W/before" "$W/after"
  return "$_rc"
}

before_after() { # BEFORE AFTER
  awk -F'\t' 'FILENAME == ARGV[1] { b[$1] = $2; next } { a[$1] = $2 }
  function row(label, k, unit, d) { if ((k in b) && (k in a) && b[k] != "" && a[k] != "") printf "  %-26s %8s -> %-8s %s\n", label, sprintf("%." d "f", b[k]), sprintf("%." d "f", a[k]), unit }
  END {
    print ""; print "Before -> after"
    row("Ping to router", "ping.router.avg", "ms", 1); row("Router ping variation", "ping.router.jitter", "ms", 1); row("Lost to router", "ping.router.loss", "%", 0)
    row("Ping to 1.1.1.1", "ping.cf.avg", "ms", 1); row("Lost to internet", "ping.cf.loss", "%", 0)
    row("DNS lookup", "dns.system.ms", "ms", 0); row("Wi-Fi signal", "wifi.rssi", "dBm", 0); row("Wi-Fi link rate", "wifi.rate", "Mbps", 0)
    row("Router processor", "router.cpu_pct", "%", 0)
    row("Download", "nq.dl", "Mbps", 0); row("Upload", "nq.ul", "Mbps", 0); row("Latency, line busy", "nq.loaded_ms", "ms", 0)
    if (b["nq.ok"] == "1" && a["nq.ok"] != "1") print "  (Speed and latency under load were not measured again. Run the deep check to compare.)"
  }' "$1" "$2"
}

# -------------------------------------------------------------- rollback
do_rollback() {
  if [ "$APPLY" = 1 ]; then
    load_pending rollback
    EXPECT_MODEL=$(get '#expect_model' "$PENDING") apply_and_remeasure "$W/plan" "$PLAN_IDS"
    return
  fi
  if [ -z "$BACKUP" ]; then
    if ! ls "$BACKUP_DIR"/*.tsv >/dev/null 2>&1; then echo "No backups in $BACKUP_DIR."; return 0; fi
    echo "Backups (newest first):"
    ls -1t "$BACKUP_DIR"/*.tsv | while IFS= read -r _b; do
      printf '  %s\n     made %s for: %s; settings: %s\n' "$_b" "$(get '#created' "$_b")" "$(get '#fixes' "$_b")" \
        "$(awk -F'\t' '!/^#/ {printf "%s%s", (n++ ? ", " : ""), $1}' "$_b")"
    done
    echo "Restore one with: network.sh rollback FILE (a dry run with a code)"
    return 0
  fi
  case "$BACKUP" in *.json) [ -f "${BACKUP%.json}.tsv" ] && BACKUP=${BACKUP%.json}.tsv ;; esac
  [ -f "$BACKUP" ] || die "network.sh: no such backup: $BACKUP"
  case "$BACKUP" in
    *.tsv) cp "$BACKUP" "$W/b.tsv" ;;
    *) json_flatten "$BACKUP" | awk -F'\t' '$1 ~ /^values\./ { sub(/^values\./, "", $1); print $1 "\t" $2; next } { print "#" $0 }' > "$W/b.tsv" ;;
  esac
  grep -v '^#' "$W/b.tsv" | awk -F'\t' '$1 != ""' > "$W/vals"
  [ -s "$W/vals" ] || die "network.sh: the backup holds no settings"
  _model=$(get '#model' "$W/b.tsv")
  # Read the current values from the router, so the dry run shows real old values.
  _keys=$(cut -f1 "$W/vals" | tr '\n' ' ')
  # shellcheck disable=SC2086 # word list on purpose
  bash "$SCRIPT_DIR/router.sh" read $_keys > "$W/live" 2>"$W/live.err" ||
    die "network.sh: could not read the router's current values ($(cat "$W/live.err")); nothing changed"
  _live_model=$(get odmpid "$W/live"); [ -n "$_live_model" ] || _live_model=$(get productid "$W/live")
  [ -z "$_model" ] || [ "$_model" = "$_live_model" ] || die "network.sh: this backup is from \"$_model\", but the router is \"$_live_model\"; nothing changed"
  awk -F'\t' 'FILENAME == ARGV[1] { cur[$1] = $2; seen[$1] = 1; next }
              { print "set\t" $1 "\t" (($1 in seen) ? cur[$1] : "?") "\t" $2 }' "$W/live" "$W/vals" > "$W/plan"
  get '#services' "$W/b.tsv" | tr ';' '\n' | sed 's/^restart_wan_if 0$/restart_wan_if_0/' | awk 'NF && $0 != "reboot" {print "svc\t" $0}' >> "$W/plan"
  printf '#expect_model\t%s\n#backup\t%s\n' "$_model" "$BACKUP" > "$W/hdr"
  echo "Restore from $BACKUP"
  echo "  made $(get '#created' "$W/b.tsv") for: $(get '#fixes' "$W/b.tsv")"
  echo "Dry run: nothing has been changed"
  show_plan_lines "$W/plan"
  grep -q 'restart_wireless' "$W/plan" && echo "     Interruption: Wi-Fi restarts; every device drops for up to a minute."
  grep -q 'restart_wan_if' "$W/plan" && echo "     Interruption: the internet drops for 10 to 30 seconds while the router reconnects."
  _ids=rollback
  case " $_keys " in *" wrs_"*) _ids="rollback,aiprotection-off" ;; esac
  save_pending rollback "$_ids" "$W/plan" "$W/hdr"
  echo
  echo "Confirmation code: $PENDING_CODE"
  echo "After the owner says yes: network.sh rollback --apply --confirm $PENDING_CODE"
}

# ----------------------------------------------------------------- watch
# Pings the router and 1.1.1.1 once a second the whole time, and records one row
# per window with the Wi-Fi signal and a DNS lookup.
do_watch() {
  is_uint "$MINUTES" && [ "$MINUTES" -ge 1 ] || die "network.sh: --minutes needs a whole number"
  is_uint "$EVERY" && [ "$EVERY" -ge 1 ] || die "network.sh: --every needs a whole number"
  # shellcheck source=parse.sh
  . "$SCRIPT_DIR/parse.sh"
  private_dir "$STATE_DIR" || die "network.sh: cannot write $STATE_DIR"
  _log="$STATE_DIR/watch-$(date '+%Y%m%d-%H%M').tsv"
  printf 'time\trssi\trate\trouter_ms\trouter_loss\tinternet_ms\tinternet_loss\tdns_ms\n' > "$_log"
  _rounds=$(( MINUTES / EVERY )); [ "$_rounds" -ge 1 ] || _rounds=1
  _count=$((EVERY * 60)); _int=1
  # The tests set NETWORK_SKILL_TEST=1 so the windows do not take minutes.
  [ "${NETWORK_SKILL_TEST:-}" = 1 ] && { _count=3; _int=0.2; }
  note "Pinging every second for $MINUTES minutes, one row per $EVERY minutes. Log: $_log"
  _gw=""; [ "$IS_MAC" = 1 ] && _gw=$(route -n get default 2>/dev/null | awk '/gateway:/{print $2; exit}')
  [ "$IS_MAC" = 1 ] || _gw=$(ip route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "via") {print $(i+1); exit}}')
  _n=0
  while [ "$_n" -lt "$_rounds" ]; do
    FACTS="$W/s"; : > "$FACTS"
    [ -n "$_gw" ] && { ping -q -c "$_count" -i "$_int" "$_gw" 2>/dev/null | parse_ping r > "$W/r"; } &
    { ping -q -c "$_count" -i "$_int" 1.1.1.1 2>/dev/null | parse_ping i > "$W/i"; } &
    wait
    cat "$W/r" "$W/i" >> "$FACTS" 2>/dev/null; rm -f "$W/r" "$W/i"
    if [ "$IS_MAC" = 1 ] && have system_profiler; then with_timeout 25 system_profiler SPAirPortDataType 2>/dev/null | parse_airport >> "$FACTS"; fi
    if have dig; then fact d.ms "$(dig +tries=1 +time=3 "w$(date +%s).example.com" 2>/dev/null | parse_dig)"; else fact d.ms -; fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date '+%H:%M')" "$(get wifi.rssi)" "$(get wifi.rate)" "$(get r.avg)" "$(get r.loss)" "$(get i.avg)" "$(get i.loss)" "$(get d.ms)" >> "$_log"
    _n=$((_n + 1))
  done
  watch_summary "$_log"
}

watch_summary() { # LOG
  awk -F'\t' 'NR == 1 { next }
  { n++; t[n] = $1; rs[n] = $2; ra[n] = $4; rl[n] = $5; ia[n] = $6; il[n] = $7; d[n] = $8 }
  function med(a, m,   i, j, x, c, s) { c = 0; for (i = 1; i <= m; i++) if (a[i] != "") s[++c] = a[i] + 0
    for (i = 2; i <= c; i++) for (j = i; j > 1 && s[j] < s[j-1]; j--) { x = s[j]; s[j] = s[j-1]; s[j-1] = x }
    return c ? s[int((c + 1) / 2)] : "" }
  END {
    if (!n) { print "No samples."; exit }
    mr = med(ra, n); mi = med(ia, n)
    printf "Watch summary: %d windows from %s to %s\n", n, t[1], t[n]
    printf "  Typical: router %s ms, internet %s ms\n", (mr == "" ? "?" : sprintf("%.1f", mr)), (mi == "" ? "?" : sprintf("%.1f", mi))
    bad = 0
    for (i = 1; i <= n; i++) {
      why = ""
      if (rl[i] != "" && rl[i] + 0 > 0) why = why " router loss " rl[i] "%"
      if (il[i] != "" && il[i] + 0 > 0) why = why " internet loss " il[i] "%"
      if (ia[i] != "" && mi != "" && ia[i] + 0 > 3 * mi && ia[i] + 0 > 30) why = why " internet " sprintf("%.0f", ia[i]) " ms"
      if (ra[i] != "" && mr != "" && ra[i] + 0 > 3 * mr && ra[i] + 0 > 20) why = why " router " sprintf("%.0f", ra[i]) " ms"
      if (rs[i] != "" && rs[i] + 0 <= -75) why = why " weak signal " rs[i] " dBm"
      if (d[i] == "") why = why " DNS failed"
      if (why != "") { bad++; print "  " t[i] ":" why }
    }
    if (!bad) print "  No slow or lossy moments in this window."
    else printf "  %d of %d windows were bad. Loss to the router points at Wi-Fi; loss only beyond it points at the provider.\n", bad, n
  }' "$1"
}

case "$CMD" in
  check) do_check check ;;
  deep) do_check deep ;;
  fix) do_fix ;;
  rollback) do_rollback ;;
  watch) do_watch ;;
  version) echo "network-skill $NETWORK_SKILL_VERSION" ;;
  help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//' ;;
  *) die "network.sh: unknown command: $CMD (try --help)" ;;
esac
