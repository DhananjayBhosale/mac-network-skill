# diagnose.awk - turn facts ("key<TAB>value") into ranked causes and fixes.
# Usage: awk -F'\t' -f diagnose.awk FACTS
#
# Output, one record per line, tab-separated:
#   F  score  id  kind  title  evidence  fixes  advice
#        kind "symptom": slowness measured during this check.
#        kind "risk": a condition that can cause slowness, not measured as slow now.
#   OK text                                        something checked and fine
#   NC text                                        something not checked, and why
#   X  fix  named_only  ready  title  gain  risk  interruption
#                                                  a router fix; ready is "yes" or the reason it cannot run
#   P  fix  key  old  new                          one setting a fix changes
#   S  fix  service                                the router service a fix restarts
#
# Scores: 60+ strong, 30-59 likely, under 30 small. Only a symptom can be the headline.

{ f[$1] = $2 }

function has(k) { return (k in f) && f[k] != "" }
function n(k) { return has(k) ? f[k] + 0 : 0 }
function r1(x) { return sprintf("%.0f", x) }
function finding(score, id, kind, title, ev, fixes, advice) {
  if (score > 100) score = 100
  printf "F\t%d\t%s\t%s\t%s\t%s\t%s\t%s\n", score, id, kind, title, ev, fixes, advice
}
function ok(t) { printf "OK\t%s\n", t }
function nc(t) { printf "NC\t%s\n", t }
function nv(k) { return f["router.nv." k] }
function hasnv(k) { return ("router.nv." k) in f }
function fixdef(id, named, title, gain, risk, drop,   ready) {
  ready = "yes"
  if (f["router.login"] != "ok") ready = "needs the router login"
  if (id in blocked) ready = blocked[id]
  printf "X\t%s\t%d\t%s\t%s\t%s\t%s\t%s\n", id, named, ready, title, gain, risk, drop
}
function set(fix, key, val) {
  if (!hasnv(key)) return
  if (nv(key) == val) return
  printf "P\t%s\t%s\t%s\t%s\n", fix, key, nv(key), val
}
function svc(fix, s) { printf "S\t%s\t%s\n", fix, s }
function mbps(bytes, secs) { return secs > 0 ? bytes * 8 / secs / 1000000 : 0 }
# lost PREFIX - how many pings got no reply.
function lost(p) { return int(n(p ".sent") * n(p ".loss") / 100 + 0.5) }

END {
  # A full-tunnel VPN takes the default route; the Wi-Fi underneath still counts.
  wifi = (f["wifi.connected"] == "1" && (f["mac.iface_kind"] == "wifi" || f["mac.iface_kind"] == "vpn"))
  logged = (f["router.login"] == "ok")
  rssi = n("wifi.rssi"); snr = n("wifi.snr"); band = f["wifi.band"]; rate = n("wifi.rate")
  dl = n("nq.dl"); ul = n("nq.ul"); have_nq = (f["nq.ok"] == "1" && has("nq.dl"))

  # ---------------------------------------------------- internet down
  if (has("ping.cf.loss") && n("ping.cf.loss") >= 100 && n("ping.gg.loss") >= 100) {
    finding(95, "no-internet", "symptom", "the internet connection is down",
      "No reply from 1.1.1.1 or 8.8.8.8" (has("ping.router.loss") && n("ping.router.loss") < 100 ? ", while the router answers." : "."),
      "", "Check the router's internet status and the modem or fibre box; if they look fine, call your internet provider.")
  }
  if (logged && hasnv("link_internet") && nv("link_internet") != "2" && nv("link_internet") != "") {
    finding(90, "wan-down", "symptom", "the router reports no internet connection", "The router's internet status is " nv("link_internet") " (2 means connected).", "",
      "Check the cable between the router's internet (WAN) port and the modem, then restart the modem.")
  }

  # ------------------------------------------- this Mac to the router
  rl = n("ping.router.loss"); ra = n("ping.router.avg"); rj = n("ping.router.jitter"); rlost = lost("ping.router")
  if (has("series.router.loss") && lost("series.router") > rlost) { rl = n("series.router.loss"); rlost = lost("series.router") }
  lan_bad = 0
  if (f["ping.router.ok"] == "1") {
    if (rlost >= 2 && rl >= 2) {
      lan_bad = 1
      finding(60 + (rl > 30 ? 30 : rl), "lan-loss", "symptom", "packets are lost between this Mac and the router",
        rlost " of " n("ping.router.sent") " pings to the router got no reply (" rl "%)." (wifi ? " This happens on the Wi-Fi link, before the internet." : ""),
        "", wifi ? "Usually weak signal or interference. Move closer, or test with a cable to confirm." : "Check the network cable and the switch port.")
    } else if (ra > 20 || rj > 15) {
      lan_bad = 1
      finding(50, "lan-latency", "symptom", "the link to the router is slow to respond",
        "Pings to the router average " r1(ra) " ms and vary by " r1(rj) " ms; a healthy home link is under 10 ms.",
        "", wifi ? "Usually interference or a busy channel. A cable or a less crowded channel helps." : "Check the cable and the switch.")
    } else ok("Link to the router: " r1(ra) " ms, " r1(rj) " ms variation, " (rlost ? rlost " lost" : "no loss"))
  }

  # ------------------------------------------------------ Wi-Fi signal
  weak = 0
  if (wifi && has("wifi.rssi")) {
    if (rssi <= -70 || (has("wifi.snr") && snr < 20)) {
      weak = 1
      finding(rssi <= -77 ? 75 : 55, "weak-signal", "symptom", "the Wi-Fi signal at this Mac is weak",
        "Signal " rssi " dBm against noise " f["wifi.noise"] " dBm, so " snr " dB above the noise (SNR). Below -70 dBm, speeds drop sharply.",
        "", "Move closer to the router or clear what stands between them; for a desk that stays put, a cable or a mesh node fixes it.")
    } else if (band == "2.4" && rssi > -65) {
      finding(35, "wrong-band", "risk", "this Mac is on 2.4 GHz although 5 GHz would be faster",
        "Connected on 2.4 GHz channel " f["wifi.channel"] " with a strong signal (" rssi " dBm); 5 GHz gives several times the speed at this signal.",
        "", (nv("smart_connect_x") == "1" ? "Smart Connect chose 2.4 GHz for this Mac. Turning Wi-Fi off and on usually moves it to 5 GHz." : "Join the 5 GHz network on this Mac."))
    } else if (rate > 0 && rate < 100 && rssi > -67) {
      finding(40, "low-rate", "symptom", "the Wi-Fi link rate is low for such a good signal",
        "Link rate " rate " Mbps at " rssi " dBm; expect several hundred Mbps.", "",
        "Usually interference or an old Wi-Fi mode. A less crowded channel can help.")
    } else {
      ok("Wi-Fi signal: " rssi " dBm, " snr " dB above the noise; " band " GHz channel " f["wifi.channel"] " at " f["wifi.width"] " MHz; link " rate " Mbps")
    }
  }

  # --------------------------------------------------- crowded channel
  if (wifi && has("wifi.nb.overlap")) {
    ov = n("wifi.nb.overlap")
    s = 0
    if (band == "2.4") s = ov >= 6 ? 45 : (ov >= 3 ? 35 : 0)
    else s = ov >= 5 ? 40 : (ov >= 3 ? 30 : 0)
    # A crowded channel matters less when the link itself measures well.
    if (s > 0 && !lan_bad && rate >= 300) s -= 15
    if (s > 0) {
      fixid = (band == "2.4" && s >= 30) ? "channel-2g" : ""
      finding(s, "crowded-channel", "risk", "the Wi-Fi channel is crowded",
        ov " other networks within range share or overlap this Mac's channel (" band " GHz, channel " f["wifi.channel"] ").", fixid,
        band == "2.4" ? "Move 2.4 GHz to the least crowded of channels 1, 6 and 11." : "Pick a quieter 5 GHz channel on the router's Wireless page, or leave it on Auto.")
      if (fixid != "") want[fixid] = 1
    } else if (has("wifi.nb.total")) ok("Wi-Fi channel: " ov " nearby networks overlap")
  }

  # ------------------------------------------------------------- DFS
  radar = n("router.log.radar"); ch = n("wifi.channel")
  dfs_ch = (band == "5" && ch >= 52 && ch <= 144)
  if (radar > 0) {
    finding(radar >= 3 ? 60 : 35, "dfs", "risk", "radar detection moved the 5 GHz Wi-Fi",
      "The router log shows " radar " radar (DFS) event" (radar > 1 ? "s" : "") " in the last day. Each one forces the 5 GHz Wi-Fi off its channel, and devices pause for up to a minute.",
      "no-dfs", "Keep the router off DFS (radar-shared) channels" (nv("wl1_bw_160") == "1" ? " and turn off 160 MHz, which needs them." : "."))
    want["no-dfs"] = 1
  } else if (dfs_ch && wifi) {
    finding(15, "dfs-channel", "risk", "the 5 GHz Wi-Fi uses a DFS (radar-shared) channel",
      "Channel " ch " must give way to radar" (has("router.log.radar") ? "; no radar events in the router log." : "; the router log was not read."), "",
      "Only a problem if the Wi-Fi drops now and then.")
  } else if (has("router.log.radar")) ok("No radar (DFS) events in the router log")

  # -------------------------------------------------- busy internet line
  rx = n("router.wan.rx_mbps"); tx = n("router.wan.tx_mbps")
  capd = have_nq ? dl : n("plan.down"); capu = have_nq ? ul : n("plan.up")
  if (has("router.wan.rx_mbps")) {
    busy = ""; line_busy = 0
    if (capd > 0 && rx >= 0.6 * capd && rx >= 5) busy = "downloading " r1(rx) " Mbps, about " r1(rx * 100 / capd) "% of the line"
    else if (capd == 0 && rx >= 50) busy = "downloading " r1(rx) " Mbps"
    if (capu > 0 && tx >= 0.6 * capu && tx >= 2) busy = busy (busy != "" ? " and " : "") "uploading " r1(tx) " Mbps, about " r1(tx * 100 / capu) "% of the upload"
    if (busy != "") {
      line_busy = 1
      finding(capd > 0 || capu > 0 ? 50 : 35, "busy-line", "symptom", "something is using most of the internet line",
        "While checking, the router was " busy ".", "",
        "Find the device on the router's Traffic Analyzer or Network Map page. Adaptive QoS keeps others usable meanwhile.")
    } else ok("Internet line load while checking: " r1(rx) " Mbps down, " r1(tx) " Mbps up")
  }
  if (has("app.1.name")) {
    am = mbps(n("app.1.in") + n("app.1.out"), n("apps.window_s"))
    if (am >= 5) finding(am >= 30 ? 45 : 25, "mac-app", "symptom", "an app on this Mac is using the network heavily",
      f["app.1.name"] " moved " r1(am) " Mbps during the check.", "", "Pause it if it is a sync or a download you do not need now.")
  }

  # -------------------------------------------------------- router load
  cpu = n("router.cpu_pct"); cmax = n("router.cpu_max_pct")
  ta = (nv("bwdpi_db_enable") == "1"); aip = (nv("wrs_protect_enable") == "1")
  cpu_high = 0
  if (has("router.cpu_pct")) {
    cs = cpu >= 80 ? 60 : (cpu >= 60 ? 40 : 0)
    if (cs > 0) {
      cpu_high = 1
      ev = "Router processor " r1(cpu) "% busy on average, busiest core " r1(cmax) "%."
      if (ta) ev = ev " Traffic Analyzer is on."
      if (aip) ev = ev " AiProtection is on."
      finding(cs, "router-cpu", "risk", "the router's processor is very busy", ev, (ta ? "traffic-analyzer-off" : ""),
        (ta ? "Turning off Traffic Analyzer statistics frees some processor time. " : "") (aip ? "AiProtection also costs processor time, but it is a security feature: turn it off only if you accept that." : "A restart can help if nothing else explains it."))
      if (ta) want["traffic-analyzer-off"] = 1
      if (!ta && !aip) want["reboot"] = 1
    } else ok("Router processor: " r1(cpu) "% busy (busiest core " r1(cmax) "%)")
  }
  if (has("router.mem_pct")) {
    if (n("router.mem_pct") >= 95) {
      finding(25, "router-memory", "risk", "the router's memory is almost full", "Memory " r1(n("router.mem_pct")) "% used" (has("router.uptime_s") ? ", up " int(n("router.uptime_s") / 86400) " days." : "."), "reboot",
        "Routers use spare memory as cache, so this is often harmless. A restart clears it if the router also feels sluggish.")
      want["reboot"] = 1
    } else ok("Router memory: " r1(n("router.mem_pct")) "% used")
  }

  # ------------------------------------------------------- bufferbloat
  qos_on = (nv("qos_enable") == "1")
  if (have_nq && has("nq.added_ms")) {
    add = n("nq.added_ms")
    bs = add >= 200 ? 80 : (add >= 100 ? 65 : (add >= 50 ? 40 : 0))
    if (bs > 0) {
      ev = "Latency rises from " f["nq.idle_ms"] " ms when idle to " f["nq.loaded_ms"] " ms when the line is busy (+" r1(add) " ms" (has("nq.rpm") ? "; " f["nq.rpm"] " round trips per minute, higher is better" : "") "). Calls, games and page loads stall whenever someone downloads or uploads."
      if (qos_on) ev = ev " QoS is already on, with limits of " r1(n("router.nv.qos_ibw") / 1000) " / " r1(n("router.nv.qos_obw") / 1000) " Mbps."
      finding(bs, "bufferbloat", "symptom", "latency jumps when the line is busy (bufferbloat)", ev, "qos-adaptive",
        qos_on ? "Lower the QoS bandwidth limits a little at a time, by hand, and test again." : "Turn on Adaptive QoS with bandwidth limits just below the measured speed.")
      want["qos-adaptive"] = 1
    } else ok("Latency under load: +" r1(add) " ms" (has("nq.rpm") ? " (" f["nq.rpm"] " round trips per minute)" : ""))
  }

  # ------------------------------------------------- internet provider
  il = n("ping.cf.loss"); ilost = lost("ping.cf")
  if (n("ping.gg.loss") < il) { il = n("ping.gg.loss"); ilost = lost("ping.gg") }
  if (has("series.cf.loss") && lost("series.cf") > ilost) { il = n("series.cf.loss"); ilost = lost("series.cf") }
  ia = n("ping.cf.avg"); if (has("ping.gg.avg") && (ia == 0 || n("ping.gg.avg") < ia)) ia = n("ping.gg.avg")
  if (f["ping.cf.ok"] == "1" && il < 100) {
    if (ilost >= 2 && il >= 2 && rlost == 0 && line_busy) {
      # A full line drops packets by itself; do not blame the provider for that.
      finding(40, "isp-loss", "symptom", "packets are lost beyond the router while the line is busy",
        il "% of pings to the internet were lost (" ilost " pings), none to the router. The line was nearly full at the time, which alone can drop packets.", "",
        "Check again when nobody is downloading. If the loss stays, restart the modem or fibre box, then report it to your provider.")
    } else if (ilost >= 2 && il >= 2 && rlost == 0) {
      finding(70, "isp-loss", "symptom", "packets are lost beyond the router, on the provider's side",
        il "% of pings to the internet were lost (" ilost " pings), while none were lost to the router.", "",
        "Restart the modem or fibre box. If it continues, report the loss to your internet provider with these numbers.")
    } else if (ia - ra > 80) {
      finding(45, "isp-latency", "symptom", "the internet itself is slow to respond",
        "Pings to 1.1.1.1 and 8.8.8.8 take " r1(ia) " ms, against " r1(ra) " ms to the router.", "",
        "Worth raising with your provider if it stays this high.")
    } else if (ilost < 2) ok("Internet: " r1(ia) " ms to 1.1.1.1 / 8.8.8.8, " (ilost ? ilost " lost" : "no loss"))
  }
  wd = n("router.log.wan_drops")
  if (wd > 0) {
    finding(wd >= 6 ? 75 : (wd >= 3 ? 60 : 40), "wan-drops", "risk", "the internet connection dropped recently",
      "The router log shows " wd " internet (WAN) disconnection" (wd > 1 ? "s" : "") " in the last day.", "",
      "Check the cable between router and modem. If the drops continue, the provider's line or modem is at fault.")
  } else if (has("router.log.wan_drops")) ok("No internet (WAN) drops in the router log")
  # Real Wi-Fi throughput is about half the link rate.
  if (has("plan.down") && have_nq) {
    pd = n("plan.down")
    if (dl < 0.6 * pd && (!wifi || dl < 0.35 * rate)) {
      finding(60, "below-plan", "symptom", "download speed is well below your plan",
        "Measured " r1(dl) " Mbps against a plan of " r1(pd) " Mbps" (wifi ? "; the Wi-Fi link (" rate " Mbps) has room for more." : "."), "",
        "Restart the modem; if it stays low, show the provider these numbers.")
    } else if (dl >= 0.6 * pd) ok("Download speed: " r1(dl) " of " r1(pd) " Mbps on your plan")
  }
  wifi_limit = 0
  if (wifi && have_nq && rate > 0 && dl >= 0.4 * rate && (!has("plan.down") || n("plan.down") >= 1.25 * dl)) {
    wifi_limit = 1
    finding(45, "wifi-limit", "symptom", "the Wi-Fi link is what limits the speed",
      "Download " r1(dl) " Mbps over a Wi-Fi link of " rate " Mbps; Wi-Fi rarely carries more than about half its link rate.", "",
      "A stronger signal, 5 GHz or a cable will lift the speed.")
  }
  if (have_nq && !has("plan.down")) ok("Speed: " r1(dl) " Mbps down, " r1(ul) " Mbps up (set PLAN_DOWN_MBPS in the config to compare with your plan)")

  # -------------------------------------------------------------- DNS
  ds = n("dns.system.ms"); dc = n("dns.cf.ms"); df = n("dns.system.fail")
  via = (f["dns.system.via_router"] == "1")
  if (df >= 2) {
    finding(60, "dns-fail", "symptom", "name lookups are failing", df " of 3 lookups through your current DNS server failed.",
      (via ? "dns-cloudflare" : ""), "Switch to a reliable DNS server such as 1.1.1.1.")
    if (via) want["dns-cloudflare"] = 1
  } else if (has("dns.system.ms") && ds >= 100 && (dc == 0 || ds >= 2 * dc)) {
    finding(ds >= 300 ? 55 : 45, "slow-dns", "symptom", "name lookups (DNS) are slow",
      "Looking up a website's address takes " ds " ms through your current DNS server, " (has("dns.cf.ms") ? dc " ms through 1.1.1.1." : "and 1.1.1.1 did not answer."),
      (via ? "dns-cloudflare" : ""), "Every new website waits for this. A faster DNS server fixes it.")
    if (via) want["dns-cloudflare"] = 1
  } else if (has("dns.system.ms")) ok("DNS lookups: " ds " ms (1.1.1.1: " (has("dns.cf.ms") ? dc " ms" : "no answer") ")")

  # --------------------------------------------------------- firmware
  if (f["router.fw_update"] == "1") {
    finding(20, "old-firmware", "risk", "a newer router firmware is available",
      "Installed " f["router.fw"] (f["router.fw_update_version"] != "" ? "; the router reports " f["router.fw_update_version"] " is available." : "."), "",
      "Update from the router's web page (Administration > Firmware Upgrade) when nobody needs the internet for 5 minutes. This skill never installs firmware.")
  } else if (f["router.fw_update"] == "0") ok("Router firmware: " f["router.fw"] " (" f["router.fw_kind"] "), no update reported")

  # ----------------------------------------------------- Mac settings
  if (n("vpn.active") > 0) {
    full = (f["vpn.default_route"] == "1")
    finding(full ? 40 : 15, "mac-vpn", "risk", "a VPN is active on this Mac",
      "Active: " (has("vpn.names") ? f["vpn.names"] : f["vpn.tunnels"]) "." (full ? " All traffic goes through it, which takes a longer route and is capped by the VPN server." : " It carries only some traffic."), "",
      "Turn the VPN off and test again; keep it only for what needs it.")
  } else if (has("vpn.active")) ok("No VPN active")
  if (f["proxy.on"] == "1") finding(30, "mac-proxy", "risk", "a proxy is set on this Mac", "System Settings has a web proxy turned on.", "", "Turn it off in System Settings > Network > Details > Proxies unless you need it.")
  if (f["relay"] == "on") finding(15, "private-relay", "risk", "iCloud Private Relay is on", "Safari traffic and lookups go through Apple's relay servers, which can add delay.", "", "Turn it off for this Wi-Fi in System Settings > Wi-Fi > Details if pages feel slow.")
  else if (f["relay"] == "unknown") nc("iCloud Private Relay: its state could not be read")
  if (n("if.ipkts") > 1000 && n("if.ierrs") / n("if.ipkts") > 0.001)
    finding(30, "if-errors", "risk", "the network interface reports receive errors", n("if.ierrs") " errors in " n("if.ipkts") " packets.", "", "On a cable, replace it. On Wi-Fi, this follows weak signal or interference.")

  # ---------------------------------------------- other devices on Wi-Fi
  wk = n("router.clients.weak")
  if (wk > 0) {
    lst = ""
    for (i = 1; i <= 10 && ("router.client.weak." i) in f; i++) {
      split(f["router.client.weak." i], wc, "|")
      lst = lst (i > 1 ? "; " : "") wc[1] " (" wc[2] " GHz, " wc[3] " dBm)"
    }
    finding(wk >= 3 ? 30 : 20, "weak-clients", "risk", wk " device" (wk > 1 ? "s have" : " has") " a weak Wi-Fi signal",
      lst ". A device with a weak signal holds the air longer and slows everyone on the same band.", "",
      "Move them closer, give them a cable, or add a mesh node.")
  } else if (has("router.clients.total")) ok("Devices: " n("router.clients.total") " online (" n("router.clients.5g") " on 5 GHz, " n("router.clients.2g") " on 2.4 GHz, " n("router.clients.wired") " wired), none with a weak signal")
  if (n("router.log.deauth_peak") >= 10)
    finding(35, "deauth", "risk", "devices were disconnected in bursts", "Up to " n("router.log.deauth_peak") " disconnect (deauthentication) messages in one minute in the router log, " n("router.log.deauth") " in the last day.", "",
      "Often Roaming Assistant pushing devices off, or a device with a bad driver. Check which device repeats in the log.")

  # ----------------------------------------------------- not checked
  st = f["router.login"]
  if (st == "no_credentials") nc("Router: no login saved. Save it once in Terminal: security add-generic-password -s asus-router -a <admin-username> -w")
  else if (st == "refused") nc("Router: the saved login was refused, and the skill will not try it again until the Keychain item changes (so the router does not lock you out). Update it with: security add-generic-password -U -s asus-router -a <admin-username> -w")
  else if (st == "captcha") nc("Router: it asks for a captcha after earlier failed logins. Log in once in the browser, then run again.")
  else if (st == "locked") nc("Router: the admin page is locked after failed logins. Wait for the lock to pass.")
  else if (st == "other_router") nc("Router: this is not the router the skill was set up with (address or hardware differs), so the login was not sent. After replacing the router, delete ~/.config/network-skill/router-pin.")
  else if (st == "not_private") nc("Router: its address is not a private home-network address, so the login was not sent. Set ROUTER_URL to the router's IP in ~/.config/network-skill/config.")
  else if (st == "no_hwaddr") nc("Router: its hardware address could not be read, so the skill cannot be sure it is your router and did not send the login. Open the router page in a browser once, then run again.")
  else if (st == "not_asus") nc("Router: the page at the router's address is not an ASUS login page, so the login was not sent")
  else if (st == "error") nc("Router: the login did not complete (no answer to the login step); try again in a minute")
  else if (st == "unreachable" || f["router.reachable"] == "0") nc("Router: its web page did not answer")
  else if (st == "skipped") nc("Router: skipped (--no-router)")
  if (has("router.pinned_now")) ok("First login: this router (" f["router.model"] ", hardware address " f["router.pinned_now"] ") is now the only one the skill sends the login to. Check it is yours.")
  if (logged && !has("router.cpu_pct")) nc("Router processor and memory: the router's answer could not be read")
  if (logged && !has("router.clients.total")) nc("Router devices: the device list could not be read" (f["router.json_plain"] == "1" ? " (it needs jq or python3)" : ""))
  if (f["mac.os"] == "Darwin" && f["wifi.connected"] != "1" && (f["mac.iface_kind"] == "wifi" || (f["wifi.connected"] == "" && f["mac.iface_kind"] != "wired")))
    nc("Wi-Fi details: could not be read, so no Wi-Fi finding was possible")
  if (f["nq.ok"] != "1") nc(f["nq.missing"] == "1" ? "Speed and bufferbloat: networkQuality is not on this system" : "Speed and latency under load: run the deep check (a 20-second load test)")
  if (logged && !has("router.log.lines")) nc("Router log: could not be read")
  if (logged && nv("bwdpi_db_enable") == "1") nc("Heaviest devices: open Traffic Analyzer > Statistic on the router's page (this skill cannot read it yet)")
  if (f["mac.os"] == "Darwin") nc("Low Data Mode: macOS has no command to read it; check System Settings > Wi-Fi > Details")
  if (f["alt.wired.ok"] == "1") ok("Wired comparison: router " r1(n("alt.wired.avg")) " ms over cable vs " r1(ra) " ms over Wi-Fi")
  else if (wifi && have_nq) nc("Wi-Fi vs wired: this Mac has no active wired connection to compare")

  # ------------------------------------------------------- fix catalog
  # Router fixes. Each sets only keys that router.sh is allowed to write.
  if (want["qos-adaptive"]) {
    # The cap applies to the whole house, so it must come from a measurement the
    # Wi-Fi did not limit, and it must never ratchet an existing limit down.
    wifi_ok = !wifi || (rssi > -67 && rate >= 3 * dl && !weak && !wifi_limit)
    if (!have_nq || ul <= 0) blocked["qos-adaptive"] = "needs a measured speed: run the deep check first"
    else if (!wifi_ok) blocked["qos-adaptive"] = "the speed was measured over a Wi-Fi link that may have limited it; run the deep check over a cable or close to the router"
    else if (qos_on) blocked["qos-adaptive"] = "QoS is already on; lower its limits by hand in small steps instead"
    else if (has("plan.down") && dl < 0.5 * n("plan.down")) blocked["qos-adaptive"] = "the measured speed is far below your plan; fix that first"
    else if (cpu_high) blocked["qos-adaptive"] = "the router's processor is already busy, and Adaptive QoS adds load"
    else if (logged && nv("TM_EULA") != "1") blocked["qos-adaptive"] = "Adaptive QoS needs the Trend Micro terms accepted once on the router's QoS page"
    fixdef("qos-adaptive", 0, "Turn on Adaptive QoS with limits at 90% of the measured speed",
      "Latency under load should drop most of the way to the idle level, so calls and games stay smooth during downloads",
      "Top speed for the whole house is capped about 10% below the measured speed; the Trend Micro engine adds some router load",
      "Internet pauses for a few seconds; Wi-Fi stays connected")
    if (have_nq && ul > 0) {
      set("qos-adaptive", "qos_enable", "1"); set("qos-adaptive", "qos_type", "1")
      set("qos-adaptive", "qos_ibw", int(dl * 900)); set("qos-adaptive", "qos_obw", int(ul * 900))
    }
    svc("qos-adaptive", "restart_qos"); svc("qos-adaptive", "restart_firewall")
  }
  if (want["traffic-analyzer-off"]) {
    fixdef("traffic-analyzer-off", 0, "Turn off Traffic Analyzer statistics",
      "Frees some router processor time", "The per-device usage charts stop collecting from now on", "None; Wi-Fi and internet stay up")
    set("traffic-analyzer-off", "bwdpi_db_enable", "0")
    svc("traffic-analyzer-off", "restart_wrs"); svc("traffic-analyzer-off", "restart_firewall")
  }
  if (want["no-dfs"]) {
    w1 = nv("wl1_chanspec"); split(w1, cp, "/"); c1 = cp[1] + 0
    if (nv("wl1_nband") != "1") blocked["no-dfs"] = "radio 1 is not reported as the 5 GHz radio on this router, so the skill will not change it"
    else if (hasnv("wl1_bw") && nv("wl1_bw") !~ /^[0-3]$/) blocked["no-dfs"] = "the 5 GHz channel width is set by hand to a value this skill does not change; set it to Auto on the Wireless page first"
    fixdef("no-dfs", 0, "Keep 5 GHz off radar (DFS) channels" (nv("wl1_bw_160") == "1" ? " and turn off 160 MHz" : ""),
      "No more Wi-Fi pauses when radar is detected", "Fewer free channels; devices that used 160 MHz drop to 80 MHz",
      "Wi-Fi restarts: every device, this Mac included, drops for up to a minute")
    set("no-dfs", "acs_dfs", "0")
    set("no-dfs", "wl1_bw_160", "0")
    # A fixed channel that is, or spans, a DFS channel goes back to automatic.
    if (w1 != "0" && w1 != "" && ((c1 >= 52 && c1 <= 144) || w1 ~ /\/160/)) set("no-dfs", "wl1_chanspec", "0")
    svc("no-dfs", "restart_wireless")
  }
  if (want["channel-2g"]) {
    best = ""; bestc = 1e9
    split("1 6 11", cands, " ")
    for (i = 1; i <= 3; i++) { c = cands[i]; t = 0
      for (k in f) if (k ~ /^wifi\.nb\.ch\.[0-9]+$/) { split(k, kk, "."); d = kk[4] - c; if (d < 0) d = -d; if (d < 5) t += f[k] }
      if (t < bestc) { bestc = t; best = c } }
    if (nv("wl0_nband") != "2") blocked["channel-2g"] = "radio 0 is not reported as the 2.4 GHz radio on this router, so the skill will not change it"
    fixdef("channel-2g", 0, "Move 2.4 GHz to channel " best " at 20 MHz",
      "Less interference on 2.4 GHz (" bestc " overlapping networks there, as seen from this Mac)",
      "A fixed channel does not follow later changes around you; a device in another room may see other networks",
      "Wi-Fi restarts: every device drops for up to a minute")
    set("channel-2g", "wl0_chanspec", best); set("channel-2g", "wl0_bw", "1")
    svc("channel-2g", "restart_wireless")
  }
  if (want["dns-cloudflare"]) {
    if (hasnv("wan0_dnsenable_x") && nv("wan0_dnsenable_x") == "0")
      blocked["dns-cloudflare"] = "the router already uses DNS servers set by hand (" nv("wan0_dns1_x") (nv("wan0_dns2_x") != "" ? ", " nv("wan0_dns2_x") : "") "), perhaps a filter you chose; change them yourself if you want"
    fixdef("dns-cloudflare", 0, "Use Cloudflare DNS (1.1.1.1) on the router",
      "Faster name lookups for every device", "Your provider's DNS (and any filtering it does) is no longer used",
      "Internet drops for 10 to 30 seconds while the router reconnects; Wi-Fi stays up")
    set("dns-cloudflare", "wan0_dnsenable_x", "0"); set("dns-cloudflare", "wan0_dns1_x", "1.1.1.1"); set("dns-cloudflare", "wan0_dns2_x", "1.0.0.1")
    svc("dns-cloudflare", "restart_wan_if_0")
  }
  if (want["reboot"]) {
    fixdef("reboot", 1, "Restart the router", "Clears memory and stuck processes",
      "None beyond the outage", "Wi-Fi and internet are down for about 3 minutes")
    svc("reboot", "reboot")
  }
  if (aip && cpu_high) {
    fixdef("aiprotection-off", 1, "Turn off AiProtection (a security feature)",
      "Frees router processor time", "The router stops blocking malicious sites and infected devices. Only with an explicit yes for this item",
      "None; Wi-Fi and internet stay up")
    set("aiprotection-off", "wrs_protect_enable", "0")
    if (nv("wrs_mals_enable") == "1") set("aiprotection-off", "wrs_mals_enable", "0")
    if (nv("wrs_vp_enable") == "1") set("aiprotection-off", "wrs_vp_enable", "0")
    if (nv("wrs_cc_enable") == "1") set("aiprotection-off", "wrs_cc_enable", "0")
    svc("aiprotection-off", "restart_wrs"); svc("aiprotection-off", "restart_firewall")
  }
}
