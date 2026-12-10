# ASUS router web API

What `scripts/router.sh` sends to the router, and the checks it makes first. The same web API serves the router's own admin page, so everything here is what a browser does.

## Before any login

`router.sh` sends the password only when all of these hold:

1. **Private address.** The router address (`ROUTER_URL`, default the Mac's default gateway) must be `http(s)://host[:port]` with nothing else (a `user@` part or a path is refused), and the host a private IPv4 address: 10/8, 172.16/12 or 192.168/16. Otherwise the status is `not_private`.
2. **ASUS page.** `GET /Main_Login.asp` returns the ASUS login page (it has the `prod_madelName` model field or the title "ASUS Login"). Otherwise `not_asus`. The model is read from `<div class="prod_madelName">`.
3. **Not locked.** The page's `login_info` shows no lock time and no captcha (ASUS turns on a captcha after two failed logins and locks the page after more). Otherwise `locked` or `captcha`.
4. **Same router.** The router's hardware address must be readable from the ARP table, or the login is not sent (`no_hwaddr`). After the first good login, the report names the model and hardware address for the owner to confirm, and `~/.config/network-skill/router-pin` (mode 600) holds the address, the router's hardware (MAC) address from the ARP table, the login type and the model. A different address, a different hardware address, or a switch from `login_v2` back to the older `login.cgi` gives `other_router`. Delete the pin file after replacing the router.
5. **Login not already refused.** After a refused login, `~/.local/state/network-skill/login-refused` records the Keychain item's modification time. The skill does not try again until the item changes (`security add-generic-password -U …`).
6. **Keychain item present.** Service `asus-router`, account = admin username. Otherwise `no_credentials`.

## Login

**Challenge login (`login_v2.cgi`, newer stock firmware, including the RT-AX86U Pro):**

1. `POST /get_Nonce.cgi` with `{"id":"<random 10 characters>"}` → `{"nonce":"…"}`. The same random id goes into the login.
2. A random client nonce `cnonce`.
3. `login_authorization = sha256("<user>:<nonce>:<password>:<cnonce>")`, hex.
4. `POST /login_v2.cgi` with `id`, `cnonce`, `login_authorization` and the usual form fields.

**Older login (`login.cgi`):** `POST /login.cgi` with `login_authorization=base64("<user>:<password>")`, sent with the ASUS app's user agent.

The request body goes to `curl` through standard input (`--data-binary @-`), and is built with the shell's `printf` builtin, so the password and the hash never appear on a command line or in a file. `curl` runs with `-q --noproxy '*'`, so `~/.curlrc` and proxy settings cannot route or log the login. Success needs both the session cookie (`asus_token`, or `asus_s_token` on some HTTPS pages) and a working `appGet.cgi` call afterwards. Only the router's own "wrong user or password" answer counts as refused: `error_status` 3 in the reply, or (for `login_v2`, which answers with a redirect) a higher `error_num` on the login page afterwards. A refused login is recorded and not retried until the Keychain item changes. A timeout or any other answer is reported as `error` and may be tried on the next run. `error_status` 7 or 8 means locked, 10 means captcha.

## Reading

`GET /appGet.cgi?hook=<hook1>%3B<hook2>…` returns JSON-like text. Only some hooks give valid JSON (`nvram_get`, `get_clientlist`); `cpu_usage` answers `{{"cpu0":{"total":"…","usage":"…"},…}}`, `netdev` a JavaScript block `netdev = { 'INTERNET':{rx:0x…,tx:0x…} }`, and `wl_control_channel` `{["7", "149"]}`. Those three, plus `memory_usage` and `uptime`, are read as text, without a JSON reader. Hooks used:

| Hook | What it gives |
|---|---|
| `nvram_get(<key>)` | One setting. Only keys in `READ_KEYS` and `WRITE_KEYS`; `router.sh read` refuses any other key, so no Wi-Fi key, password or VPN key can be read |
| `cpu_usage(appobj)` | Per-core busy and total counters; read twice to get the busy share |
| `memory_usage(appobj)` | Total and used memory |
| `netdev(appobj)` | Byte counters (hex) per interface; `INTERNET_rx/tx` read twice give the current internet load |
| `uptime()` | Seconds since boot |
| `get_clientlist(appobj)` | Devices: `isOnline`, `isWL` (0 wired, 1 2.4 GHz, 2 5 GHz), `rssi`, `curTx`, nickname |
| `wl_control_channel(appobj)` | The control channel per band |

The system log is the text area in `GET /Main_LogStatus_Content.asp`. The skill counts WAN disconnections, radar (DFS) events and deauthentications in the last 24 hours, skipping 10 minutes after boot and after its own changes. Log lines are never stored.

`GET /Logout.asp` ends the session. ASUS allows one admin session, so a check can sign the owner out of the router page.

Firmware: `firmver`, `buildno`, `extendno`. Asuswrt-Merlin has a dotted `buildno` (for example `388.8`); stock has digits (for example `102`). `webs_state_flag=1` means the router knows of a newer firmware.

## Writing

`POST /applyapp.cgi` with `action_mode=apply`, `rc_service=<services joined by ;>` and one field per setting. `router.sh apply`:

1. Checks every plan line against the allow-lists (below) and the value pattern `^[A-Za-z0-9./:_-]{0,64}$`. AiProtection keys also need `--allow-security`.
2. Logs in and reads every key in the plan. If a live value differs from the one the owner was shown, it stops (exit 6) and changes nothing.
3. Checks the model when the plan names one (rollback).
4. Writes the backup (`.tsv`, read back and compared, and `.json`, both mode 600). If the backup cannot be written, it stops (exit 4).
5. Sends the change. After a Wi-Fi or WAN restart it waits for the router (up to 150 seconds), logs in once more, and reads each setting back: `CHANGED`, `NOT_CHANGED` or `UNVERIFIED` (exit 7 if any is not confirmed).

### Settings a fix may write (`WRITE_KEYS`)

| Key | Meaning | Fix |
|---|---|---|
| `qos_enable` | QoS on (1) / off (0) | `qos-adaptive` |
| `qos_type` | 1 = Adaptive QoS | `qos-adaptive` |
| `qos_ibw`, `qos_obw` | Download / upload limit, kbit/s | `qos-adaptive` |
| `bwdpi_db_enable` | Traffic Analyzer statistics | `traffic-analyzer-off` |
| `acs_dfs` | Auto channel may pick DFS channels | `no-dfs` |
| `wl1_bw_160` | 160 MHz on 5 GHz | `no-dfs` |
| `wl1_chanspec` | 5 GHz channel; 0 = auto | `no-dfs` |
| `wl0_chanspec`, `wl0_bw` | 2.4 GHz channel and width (1 = 20 MHz) | `channel-2g` |
| `wan0_dnsenable_x`, `wan0_dns1_x`, `wan0_dns2_x` | Use the provider's DNS (1), or the two servers given | `dns-cloudflare` |
| `wrs_protect_enable`, `wrs_mals_enable`, `wrs_vp_enable`, `wrs_cc_enable` | AiProtection switches (security; need `--allow-security`) | `aiprotection-off` |

### Services (`WRITE_SERVICES`)

`restart_wireless` (Wi-Fi drops up to a minute), `restart_qos`, `restart_firewall`, `restart_wrs`, `restart_wan_if_0` (internet drops 10–30 seconds), `reboot` (about 3 minutes).

Wi-Fi names and passwords, admin and remote access, port forwarding, firmware and factory reset are not on these lists, so `router.sh` cannot change them.
