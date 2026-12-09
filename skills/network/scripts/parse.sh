# shellcheck shell=bash
# parse.sh - turn the output of system tools and of the router into facts.
# Source it; do not run it. Every parser reads stdin and prints "key<TAB>value"
# lines. None of them stores network names, addresses or device names unless the
# function says so.

# parse_airport - `system_profiler SPAirPortDataType` text.
# Prints wifi.* facts for the current network and a summary of the other networks
# in range (their channels only). Network names are read only to leave the
# current network's other bands out of the neighbour count; they are not printed.
parse_airport() {
  awk '
  function indent(s) { match(s, /^ */); return RLENGTH }
  function chinfo(v, arr,   a, n, b) {
    # "149 (5GHz, 80MHz)" -> arr["ch"]=149 arr["band"]=5 arr["width"]=80
    arr["ch"] = ""; arr["band"] = ""; arr["width"] = ""
    n = split(v, a, /[ (),]+/)
    arr["ch"] = a[1] + 0
    for (b = 2; b <= n; b++) {
      if (a[b] ~ /GHz$/) { sub(/GHz$/, "", a[b]); arr["band"] = (a[b] == "2" ? "2.4" : a[b]) }
      if (a[b] ~ /MHz$/) { sub(/MHz$/, "", a[b]); arr["width"] = a[b] + 0 }
    }
    if (arr["band"] == "") arr["band"] = (arr["ch"] <= 14 ? "2.4" : "5")
    if (arr["width"] == "") arr["width"] = 20
  }
  function block5(ch) {
    if (ch >= 36 && ch <= 48) return 36;  if (ch >= 52 && ch <= 64) return 52
    if (ch >= 100 && ch <= 112) return 100; if (ch >= 116 && ch <= 128) return 116
    if (ch >= 132 && ch <= 144) return 132; if (ch >= 149 && ch <= 161) return 149
    return ch
  }
  {
    line = $0; ind = indent(line); t = line; sub(/^ +/, "", t)
    if (t == "Current Network Information:") { sec = "cur"; base = ind; next }
    if (t == "Other Local Wi-Fi Networks:") { sec = "other"; base = ind; next }
    if (t ~ /^Status: /) { st = t; sub(/^Status: /, "", st) }
    if (sec != "" && ind <= base) sec = ""
    if (sec == "") next
    if (ind == base + 2 && t ~ /:$/) {
      name = substr(t, 1, length(t) - 1)
      if (sec == "cur") curname = name
      else { n++; nname[n] = name; nch[n] = ""; nrssi[n] = "" }
      next
    }
    k = t; sub(/:.*/, "", k); v = t; sub(/^[^:]*: */, "", v)
    if (sec == "cur") {
      if (k == "PHY Mode") phy = v
      else if (k == "Channel") cch = v
      else if (k == "Security") sec_mode = v
      else if (k == "Signal / Noise") {
        m = v; gsub(/[^-0-9 ]/, " ", m); split(m, nums, / +/); c = 0
        for (i = 1; i in nums; i++) if (nums[i] != "") { c++; if (c == 1) rssi = nums[i]; else if (c == 2) noise = nums[i] } }
      else if (k == "Transmit Rate") rate = v + 0
      else if (k == "MCS Index") mcs = v + 0
    } else if (n > 0) {
      if (k == "Channel") nch[n] = v
      else if (k == "Signal / Noise") { m = v; gsub(/[^-0-9 ]/, " ", m); split(m, nums, / +/)
        for (i = 1; i in nums; i++) if (nums[i] != "") { nrssi[n] = nums[i]; break } }
    }
  }
  END {
    connected = (cch != "") ? 1 : 0
    if (st != "") connected = (st ~ /Connected/ && cch != "") ? 1 : 0
    print "wifi.connected\t" connected
    if (!connected) exit
    chinfo(cch, me)
    print "wifi.channel\t" me["ch"]; print "wifi.band\t" me["band"]; print "wifi.width\t" me["width"]
    if (phy != "") print "wifi.phy\t" phy
    if (sec_mode != "") print "wifi.security\t" sec_mode
    if (rssi != "") print "wifi.rssi\t" rssi
    if (noise != "") print "wifi.noise\t" noise
    if (rssi != "" && noise != "") print "wifi.snr\t" (rssi - noise)
    if (rate != "") print "wifi.rate\t" rate
    if (mcs != "") print "wifi.mcs\t" mcs
    redacted = (curname == "" || curname ~ /redacted/)
    total = 0; overlap = 0
    for (i = 1; i <= n; i++) {
      if (nch[i] == "") continue
      if (!redacted && nname[i] == curname) continue
      # Networks too faint to interfere much are left out when their signal is known.
      if (nrssi[i] != "" && nrssi[i] + 0 < -80) continue
      chinfo(nch[i], o); total++
      if (o["band"] == "2.4") { c24[o["ch"]]++; d = o["ch"] - me["ch"]; if (d < 0) d = -d
        if (me["band"] == "2.4" && d < 5) overlap++ }
      else if (o["band"] == "5") { b = block5(o["ch"]); blk[b]++
        if (me["band"] == "5" && (o["ch"] == me["ch"] || (me["width"] >= 80 && b == block5(me["ch"])) || (me["width"] == 40 && int((o["ch"] - 36) / 8) == int((me["ch"] - 36) / 8)))) overlap++ }
    }
    print "wifi.nb.total\t" total
    print "wifi.nb.overlap\t" overlap
    for (c in c24) print "wifi.nb.ch." c "\t" c24[c]
    for (b in blk) print "wifi.nb.blk." b "\t" blk[b]
  }'
}

# parse_ping PREFIX - `ping -q` summary (macOS or Linux) -> PREFIX.loss/.avg/.jitter/.max
parse_ping() {
  awk -v p="$1" '
  /packets transmitted/ { for (i = 1; i <= NF; i++) if ($i ~ /%$/) { l = $i; sub(/%/, "", l); loss = l + 0 }
                          sent = $1 + 0; got = 1 }
  /(round-trip|rtt) min\/avg\/max/ { split($0, a, "= "); split(a[2], v, "/"); mn = v[1]; avg = v[2]; mx = v[3]; sd = v[4]; sub(/ .*/, "", sd) }
  END { if (!got) { print p ".ok\t0"; exit }
        print p ".ok\t1"; print p ".sent\t" sent; print p ".loss\t" loss
        if (avg != "") { print p ".avg\t" avg; print p ".min\t" mn; print p ".max\t" mx; print p ".jitter\t" sd } }'
}

# parse_dig - `dig` output -> the query time in ms, or nothing when it failed.
parse_dig() {
  awk '/^;; Query time:/ { t = $4 } /status: (NOERROR|NXDOMAIN)/ { okst = 1 } /status: (SERVFAIL|REFUSED)/ { bad = 1 }
       END { if (t != "" && !bad) print t }'
}

# parse_netstat IFACE - `netstat -I IFACE` (macOS) -> if.* counters.
# Counted from the right, because the address column can be empty.
parse_netstat() {
  awk -v ifc="$1" '$1 == ifc && $3 ~ /^<Link#/ && !done {
      print "if.ipkts\t" $(NF-4); print "if.ierrs\t" $(NF-3); print "if.opkts\t" $(NF-2)
      print "if.oerrs\t" $(NF-1); print "if.coll\t" $NF; done = 1 }'
}

# parse_nq - `networkQuality -v` (or -s) output -> nq.* facts. Speeds in Mbps.
parse_nq() {
  awk '
  function mbps(v, u) { v = v + 0; if (u ~ /^G/) return v * 1000; if (u ~ /^K/) return v / 1000; if (u ~ /^b/) return v / 1000000; return v }
  /==== SUMMARY ====/ { insum = 1 }
  {
    t = $0; sub(/^ +/, "", t)
    if (t ~ /^(Uplink|Upload) capacity: /) { split(t, a, " "); ul = mbps(a[3], a[4]) }
    else if (t ~ /^(Downlink|Download) capacity: /) { split(t, a, " "); dl = mbps(a[3], a[4]) }
    else if (t ~ /^Responsiveness: /) {
      g = t; sub(/^Responsiveness: /, "", g); grade = g; sub(/ .*/, "", grade)
      if (match(g, /[0-9.]+ RPM/)) { r = substr(g, RSTART, RLENGTH); sub(/ RPM/, "", r); rpm = r + 0 }
      if (match(g, /[0-9.]+ milliseconds/)) { r = substr(g, RSTART, RLENGTH); sub(/ milliseconds/, "", r); lms = r + 0 }
    }
    else if (t ~ /^Idle Latency: /) {
      g = t
      if (match(g, /[0-9.]+ milliseconds/)) { r = substr(g, RSTART, RLENGTH); sub(/ milliseconds/, "", r); ims = r + 0 }
      if (match(g, /[0-9.]+ RPM/)) { r = substr(g, RSTART, RLENGTH); sub(/ RPM/, "", r); irpm = r + 0 }
    }
    else if (t ~ /^Interface: /) { ifc = t; sub(/^Interface: /, "", ifc) }
  }
  END {
    if (dl == "" && ul == "" && rpm == "") { print "nq.ok\t0"; exit }
    print "nq.ok\t1"
    if (dl != "") printf "nq.dl\t%.1f\n", dl
    if (ul != "") printf "nq.ul\t%.1f\n", ul
    if (rpm != "") { if (lms == "" && rpm > 0) lms = 60000 / rpm; print "nq.rpm\t" int(rpm + 0.5) }
    if (grade != "") print "nq.grade\t" grade
    if (lms != "") printf "nq.loaded_ms\t%.0f\n", lms
    if (ims == "" && irpm > 0) ims = 60000 / irpm
    if (ims != "") printf "nq.idle_ms\t%.0f\n", ims
    if (ims != "" && lms != "") printf "nq.added_ms\t%.0f\n", (lms > ims ? lms - ims : 0)
    if (ifc != "") print "nq.iface\t" ifc
  }'
}

# parse_nettop SECONDS - `nettop -P -L 2 -d -x -J bytes_in,bytes_out` -> the five apps
# that moved the most data in the last sample (app.N.name/.in/.out, bytes).
parse_nettop() {
  awk -F',' -v secs="$1" '
  /^,bytes_in,bytes_out/ { blk++; delete tin; delete tout; delete seen; next }
  blk > 0 && NF >= 3 {
    line = $0; sub(/,$/, "", line)
    n = split(line, a, ","); out = a[n] + 0; inb = a[n-1] + 0
    name = a[1]; for (i = 2; i <= n - 2; i++) name = name "," a[i]
    sub(/\.[0-9]+$/, "", name); sub(/ +$/, "", name)
    tin[name] += inb; tout[name] += out; seen[name] = 1
  }
  END {
    print "apps.window_s\t" secs
    for (k = 1; k <= 5; k++) {
      best = ""; bv = 0
      for (nm in seen) if (!(nm in used) && tin[nm] + tout[nm] > bv) { bv = tin[nm] + tout[nm]; best = nm }
      if (best == "") break
      used[best] = 1
      print "app." k ".name\t" best; print "app." k ".in\t" tin[best]; print "app." k ".out\t" tout[best]
    }
  }'
}

# parse_syslog NOW UPTIME APPLIES - the router's system log -> counts of internet
# (WAN) drops, radar (DFS) events and disconnect messages in the last 24 hours.
# NOW is "Y m d H M S" local time; UPTIME the router's seconds since boot. Events
# in the 10 minutes after the router started, or after a change this skill made
# (APPLIES: one "Y m d H M S" line per change), are left out: those are expected.
parse_syslog() {
  awk -v now="$1" -v up="${2:-}" -v applies="${3:-}" '
  function days(y, m, d) { if (m <= 2) { y--; m += 12 } return 365 * y + int(y / 4) - int(y / 100) + int(y / 400) + int((153 * (m - 3) + 2) / 5) + d }
  function secs(y, mo, d, h, mi, s) { return ((days(y, mo, d) * 24 + h) * 60 + mi) * 60 + s }
  BEGIN {
    split(now, n, " "); NOW = secs(n[1], n[2], n[3], n[4], n[5], n[6]); NY = n[1]; NM = n[2] + 0
    split("jan feb mar apr may jun jul aug sep oct nov dec", mn, " "); for (i = 1; i <= 12; i++) MON[mn[i]] = i
    BOOT = (up ~ /^[0-9]+$/) ? NOW - up : -1
    na = 0
    if (applies != "") while ((getline l < applies) > 0) { split(l, a, " "); if (a[6] != "") AP[++na] = secs(a[1], a[2], a[3], a[4], a[5], a[6]) }
  }
  { lines++; l = tolower($0) }
  {
    m = MON[substr(l, 1, 3)]; if (!m) next
    rest = substr(l, 5); sub(/^ +/, "", rest)
    split(rest, t, /[ :]+/); d = t[1] + 0; h = t[2] + 0; mi = t[3] + 0; s = t[4] + 0
    y = NY; if (m > NM) y--
    ts = secs(y, m, d, h, mi, s)
    if (ts > NOW + 3600 || NOW - ts > 86400) next
    if (BOOT >= 0 && ts >= BOOT - 60 && ts < BOOT + 600) next
    for (i = 1; i <= na; i++) if (ts >= AP[i] && ts < AP[i] + 600) next
    if (!first || ts < first) first = ts
    if (l ~ /wan(\([0-9]\))?[ _]connection: *(wan was exceptionally disconnected|ethernet link down|isp.s dhcp did not function properly|cable is not attached)/ || l ~ /wan[0-9 _()]*link down/) wan++
    if (l ~ /radar/ && l ~ /(detect|found|dfs)/) radar++
    if (l ~ /deauth/) { deauth++; k = int(ts / 60); pm[k]++; if (pm[k] > peak) peak = pm[k] }
  }
  END { print "router.log.lines\t" lines + 0
        if (first) printf "router.log.hours\t%.0f\n", (NOW - first) / 3600
        print "router.log.wan_drops\t" wan + 0; print "router.log.radar\t" radar + 0
        print "router.log.deauth\t" deauth + 0; print "router.log.deauth_peak\t" peak + 0 }'
}

# html_textarea - print the text inside the first <textarea> of an HTML page,
# with the common entities decoded.
html_textarea() {
  awk '
  { s = $0
    if (!inside) { i = index(tolower(s), "<textarea"); if (!i) next
      s = substr(s, i); j = index(s, ">"); if (!j) next; s = substr(s, j + 1); inside = 1 }
    k = index(tolower(s), "</textarea>")
    if (k) { s = substr(s, 1, k - 1) }
    gsub(/&lt;/, "<", s); gsub(/&gt;/, ">", s); gsub(/&quot;/, "\"", s); gsub(/&#39;/, "\047", s); gsub(/&amp;/, "\\&", s)
    if (!(k && s == "")) print s
    if (k) exit }'
}
