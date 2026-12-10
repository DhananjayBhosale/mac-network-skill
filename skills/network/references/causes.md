# Causes, thresholds and fixes

Every finding `scripts/diagnose.awk` can report. Each has an id, a score from 0 to 100, a kind, and sometimes a router fix.

- **Score:** 60 and up is strong, 30 to 59 likely, under 30 small.
- **Kind:** a *symptom* is slowness measured during this check. A *risk* is a condition that can cause slowness but was not measured as slow right now.
- **Headline:** only a symptom scoring 30 or more can be the headline ("Your network is slow mainly because …"). With none, the report says no slowdown was measured and lists risks scoring 30 or more as "things that can make it slow at other times".
- **Wi-Fi** below means this Mac is connected over Wi-Fi (also when a VPN sits on top of it).
- **Lost pings** are counted, not just the percentage: the check sends 40 pings to each target, and one lost ping is never a finding.

## Symptoms

| id | Triggers when | Score | Fix |
|---|---|---|---|
| `no-internet` | Every ping to 1.1.1.1 and 8.8.8.8 lost | 95 | — |
| `wan-down` | Router's `link_internet` is not 2 | 90 | — |
| `lan-loss` | At least 2 pings and 2% lost to the router (40-ping check, or the 60-ping deep series) | 60 + loss %, up to 90 | — |
| `lan-latency` | Router ping average over 20 ms, or variation over 15 ms | 50 | — |
| `weak-signal` | Signal −70 dBm or weaker, or SNR under 20 dB | 75 at −77 dBm or weaker, else 55 | — |
| `low-rate` | Link under 100 Mbps with a signal better than −67 dBm | 40 | — |
| `busy-line` | Router's internet traffic at 60%+ of the measured (or plan) speed, or 50+ Mbps when no speed is known | 50 (35 without a speed) | — |
| `mac-app` | One app on this Mac moves 5+ Mbps (`nettop`) | 45 at 30+ Mbps, else 25 | — |
| `bufferbloat` | Latency under load minus idle (`networkQuality`) is +50 ms or more | 80 at +200, 65 at +100, 40 at +50 | `qos-adaptive` |
| `isp-loss` | At least 2 pings and 2% lost to the internet while none are lost to the router | 70; 40 when the line was nearly full at the time (`busy-line`), since a full line drops packets by itself | — |
| `isp-latency` | Internet ping is more than 80 ms above the router ping | 45 | — |
| `below-plan` | Download under 60% of `PLAN_DOWN_MBPS`, and (on Wi-Fi) under 35% of the link rate | 60 | — |
| `wifi-limit` | Download is 40%+ of the Wi-Fi link rate (and not far below the plan) | 45 | — |
| `dns-fail` | 2 or 3 of 3 lookups failed | 60 | `dns-cloudflare` if the Mac uses the router's DNS |
| `slow-dns` | Lookup 100 ms or more and at least twice 1.1.1.1's time | 55 at 300+ ms, else 45 | `dns-cloudflare` if the Mac uses the router's DNS |

## Risks

| id | Triggers when | Score | Fix |
|---|---|---|---|
| `wan-drops` | WAN disconnections in the last 24 hours of the router log | 75 at 6+, 60 at 3+, else 40 | — |
| `dfs` | Radar (DFS) events in the last 24 hours | 60 at 3+, else 35 | `no-dfs` |
| `router-cpu` | Router processor average 60%+ | 60 at 80%+, else 40 | `traffic-analyzer-off` if it is on |
| `crowded-channel` | 3+ overlapping networks stronger than −80 dBm | 2.4 GHz: 45 at 6+, else 35. 5 GHz: 40 at 5+, else 30. Minus 15 when the link measures fine at 300+ Mbps | `channel-2g` (2.4 GHz only) |
| `mac-vpn` | A VPN is connected | 40 if it carries all traffic, else 15 | — |
| `wrong-band` | On 2.4 GHz with a signal better than −65 dBm | 35 | — |
| `deauth` | 10+ deauthentication messages in one minute in the router log | 35 | — |
| `mac-proxy` | A web proxy is set | 30 | — |
| `if-errors` | Receive errors above 0.1% of 1000+ packets | 30 | — |
| `weak-clients` | Other devices at −72 dBm or weaker | 30 at 3+, else 20 | — |
| `router-memory` | Memory 95%+ | 25 | `reboot` (named only) |
| `old-firmware` | The router reports a newer firmware | 20 | — (recommend the update; never installed) |
| `dfs-channel` | On a DFS channel (52–144) with no radar logged | 15 | — |
| `private-relay` | iCloud Private Relay is on | 15 | — |

The router log is counted over the last 24 hours only. Lines in the 10 minutes after the router started, and after each change this skill applied, are left out, because those restarts log drops of their own.

## Fixes

A fix is offered only when the router login worked. `named only` fixes appear in the report but run only with `--only`.

| id | Settings | Services restarted | Interruption | Blocked when |
|---|---|---|---|---|
| `qos-adaptive` | `qos_enable=1`, `qos_type=1`, `qos_ibw`/`qos_obw` = 90% of measured down/up, in kbit/s | `restart_qos`, `restart_firewall` | Internet pauses a few seconds | No deep check with upload measured; Wi-Fi may have limited the test (signal −67 dBm or weaker, link under 3× the download, weak signal, or `wifi-limit`); QoS already on; speed under half the plan; router processor 60%+; Trend Micro terms not accepted (`TM_EULA`) |
| `traffic-analyzer-off` | `bwdpi_db_enable=0` | `restart_wrs`, `restart_firewall` | None | — |
| `no-dfs` | `acs_dfs=0`, `wl1_bw_160=0`; `wl1_chanspec=0` (auto) if fixed on a DFS channel or at 160 MHz | `restart_wireless` | Wi-Fi restarts, up to a minute | `wl1_bw` set to a value outside 0–3 |
| `channel-2g` | `wl0_chanspec` = least crowded of 1, 6, 11 (as the Mac sees it); `wl0_bw=1` (20 MHz) | `restart_wireless` | Wi-Fi restarts, up to a minute | — |
| `dns-cloudflare` | `wan0_dnsenable_x=0`, `wan0_dns1_x=1.1.1.1`, `wan0_dns2_x=1.0.0.1` | `restart_wan_if_0` | Internet drops 10–30 seconds | — |
| `reboot` (named only) | — | `reboot` | Everything down about 3 minutes | Applied on its own |
| `aiprotection-off` (named only, security) | `wrs_protect_enable=0`, and `wrs_mals_enable`, `wrs_vp_enable`, `wrs_cc_enable` if on | `restart_wrs`, `restart_firewall` | None | Offered only when the processor is 60%+ busy |

There is no 5 GHz channel fix. A fixed 5 GHz channel picked from one room's scan can make things worse elsewhere; the router's automatic choice is kept.

## Not checked

The report says when something could not be measured: the router (with the login status and what to do), Wi-Fi details, speed under load (needs `deep`), the router log, the heaviest devices (Traffic Analyzer's statistics page), Low Data Mode (macOS has no command for it), and the Wi-Fi vs wired comparison.
