# network

An agent skill that finds out why your home network is slow and fixes it. It is built for a Mac and an ASUS router (stock Asuswrt or Asuswrt-Merlin).

Type `/network` in your coding agent, or say "my internet is slow". The agent measures your Mac's Wi-Fi, ping and DNS, reads the router, ranks the likely causes with evidence, and offers fixes. It changes a router setting only after it shows you a dry run and you say yes.

It works with any agent that loads `SKILL.md` skills: Claude Code, Codex and others. The scripts also work on their own from a terminal.

## What it does

| Command | What happens |
|---|---|
| `check` | Read-only, about 30 seconds. Measures the Mac (Wi-Fi signal, noise, channel, link rate, ping, DNS, errors, VPN, proxy, iCloud Private Relay, busiest apps) and reads the router (firmware, CPU, memory, internet status and load, Wi-Fi settings, QoS, AiProtection, Traffic Analyzer, weak devices, log counts). |
| `deep` | `check`, plus Apple's `networkQuality` load test (about 20 seconds, shows bufferbloat), a 30-second ping series and a Wi-Fi vs wired comparison. It uses the whole line, so it slows everyone's internet while it runs. |
| `fix` | Dry run: lists the router changes that would help, each setting as old value to new value, and prints a confirmation code. `fix --apply --confirm CODE` applies exactly that plan. Saves a backup first and checks the result after. |
| `rollback` | Lists backups, or shows a restore as a dry run with its own code; `rollback --apply --confirm CODE` restores. |
| `watch` | Pings the router and 1.1.1.1 every second for an hour, one row per 5-minute window (change with `--minutes` and `--every`), then lists the bad windows. For a network that is slow only at certain times. |

`--json` on `check` and `deep` prints one JSON object. `--no-router` skips the router.

## What it never does

- Change Wi-Fi names or passwords.
- Reset the router or flash firmware.
- Open ports, or turn on remote admin.
- Turn off a security feature unless you name it (`aiprotection-off`, after the dry run says what you lose).
- Restart the router without a yes for that restart.

The router script cannot write these settings at all. They are not on its allow-list.

## Safety model

| Layer | What it does |
|---|---|
| Dry run, then yes | `fix` and `rollback` print every setting with its old and new value, save that plan, and print an 8-character confirmation code. Only `--apply --confirm CODE` changes the router, and it sends exactly the saved plan. A wrong or missing code, or a plan older than 30 minutes, refuses (exit 2). The agent uses the code only after you say yes to the list it showed. |
| Nothing changed underneath | Before sending, the live values are read again. If any differs from the dry run's old value, nothing is changed (exit 6). |
| Allow-listed settings | `router.sh` can write only the keys in `WRITE_KEYS` and restart only the services in `WRITE_SERVICES`, and each value must match `^[A-Za-z0-9./:_-]{0,64}$`. Anything else is refused. |
| Backup before change | The current values are saved to `~/.config/network-skill/backups/<time>.tsv` (read back to check it) and `.json` first. If the backup cannot be written, nothing changes (exit 4). |
| Right router only | The password is sent only to a private address that shows an ASUS login page, and after the first login only to the same router (address, hardware address and login type, saved in `~/.config/network-skill/router-pin`). |
| Verify after | The script waits for the router to answer again, logs in once more, reads each setting back and reports `CHANGED`, `NOT_CHANGED` or `UNVERIFIED` (exit 7 if any is not confirmed), then measures again and shows before and after. |
| Undo | `rollback` restores a backup. It takes its own backup first, so it can be undone too. |
| One restart at a time | `reboot` and `aiprotection-off` run only when named with `--only`. `reboot` runs on its own. |
| No retried logins | A refused login is not tried again until the Keychain item changes. Two failures turn on the router's captcha, and more lock the admin page. The script stops and says so. |
| Password stays in Keychain | The password is read from the macOS Keychain, never printed, never written to a file, never on a command line. |
| No root | The script refuses to run as root. |

## Sample report

Illustrative output. The numbers are made up.

```text
Network check, 2026-12-09 20:14 (deep, read-only)

Your network is slow mainly because latency jumps when the line is busy (bufferbloat).

What was measured
  Wi-Fi at this Mac: 5 GHz channel 36, 80 MHz, 802.11ax; signal -50 dBm, 45 dB above the noise; link 1200 Mbps
  Speed: 100 Mbps down, 50 Mbps up; latency 20 ms idle, 130 ms when the line is busy

Causes, most likely first
  1. [strong] Latency jumps when the line is busy (bufferbloat)
     Evidence: Latency rises from 20 ms when idle to 130 ms when the line is busy (+110 ms; 462 round trips per minute) ...
     What helps: Turn on Adaptive QoS with bandwidth limits just below the measured speed.
     Router fix: qos-adaptive

Router fixes (nothing has been changed)
  qos-adaptive: Turn on Adaptive QoS with limits at 90% of the measured speed
     Gain: ... Risk: ... Interruption: Internet pauses for a few seconds; Wi-Fi stays connected.
```

The headline names only something measured as slow. Conditions that could cause slowness but were not measured as slow right now are listed under "Could also matter". The full report also lists "Small things", "Checked and fine" and "Not checked". The agent reports in this shape and then asks one question: may I apply these fixes?

## Fix catalog

What `fix` can change. Settings are router (nvram) keys. Full detail: [`skills/network/references/causes.md`](skills/network/references/causes.md).

| Fix id | Settings changed | Interruption | Offered when |
|---|---|---|---|
| `qos-adaptive` | `qos_enable=1`, `qos_type=1`, `qos_ibw` and `qos_obw` at 90% of the measured speed | Internet pauses a few seconds | Bufferbloat found in a `deep` run over a good link (Wi-Fi did not limit the test), QoS off, router processor not busy, and the Trend Micro terms accepted once on the router's QoS page |
| `traffic-analyzer-off` | `bwdpi_db_enable=0` | None | Router processor 60% or more busy and Traffic Analyzer on |
| `no-dfs` | `acs_dfs=0`, `wl1_bw_160=0`; `wl1_chanspec=0` (auto) when fixed on a DFS channel or at 160 MHz | Wi-Fi restarts, about a minute | Radar events in the router log in the last day |
| `channel-2g` | `wl0_chanspec` (channel 1, 6 or 11), `wl0_bw=1` (20 MHz) | Wi-Fi restarts, up to a minute | Crowded 2.4 GHz channel (as this Mac sees it) |
| `dns-cloudflare` | `wan0_dnsenable_x=0`, `wan0_dns1_x=1.1.1.1`, `wan0_dns2_x=1.0.0.1` | Internet drops 10 to 30 seconds | DNS failing or slow, and the Mac uses the router's DNS |
| `reboot` | none (restarts the router) | Wi-Fi and internet down about 3 minutes | High router CPU with nothing else to turn off, or memory at 95% or more. Only with `--only reboot` |
| `aiprotection-off` | `wrs_protect_enable=0`, plus `wrs_mals_enable`, `wrs_vp_enable`, `wrs_cc_enable` if on | None | High router CPU and AiProtection on. Only with `--only aiprotection-off` |

Things the skill advises but never does: a firmware update, moving the Mac or router, a cable or mesh node, turning off a VPN or iCloud Private Relay, and calling your internet provider with the numbers.

## Requirements

- macOS, with bash 3.2 or newer (the system bash is fine), `curl` and the built-in tools. Nothing to install.
- `jq` or `python3` is optional. It makes the router's client list easier to read. Without both, the skill falls back to a plain reader that handles only the flat parts.
- Linux runs the router part and the ping and DNS parts only. The Wi-Fi, VPN, proxy and `networkQuality` checks are macOS-only.
- An ASUS router with the admin web page on your network.

## Install

Clone once, then link the skill into the folders your agent reads:

```bash
git clone https://github.com/DhananjayBhosale/mac-network-skill.git ~/.local/share/network-skill

mkdir -p ~/.claude/skills ~/.codex/skills
ln -s ~/.local/share/network-skill/skills/network ~/.claude/skills/network
ln -s ~/.local/share/network-skill/skills/network ~/.codex/skills/network
```

The repository is private for now, so you need access to clone it. `git pull` in the clone updates the skill.

## First run

Save the router login once, in Terminal. `security` asks for the password; it never appears on a command line:

```bash
security add-generic-password -s asus-router -a <admin-username> -w
```

Then run a check:

```bash
~/.local/share/network-skill/skills/network/scripts/network.sh check
```

Or type `/network` in your agent.

**The first live router login and read must be checked by the owner.** The router code was built from the published Asuswrt API and from recorded fixtures. The router used in development showed the newer `login_v2.cgi` challenge login, and the older `login.cgi` path is untested on real hardware. If anything reads wrong, run `network.sh check --json` and open an issue with the router's model and firmware version. Never include the password. The JSON can hold device names and MAC addresses, so remove them first.

## Use

In your agent: `/network`, or say "my Wi-Fi is slow", "check my router", "why is my internet laggy".

The script on its own:

```bash
cd ~/.local/share/network-skill/skills/network

scripts/network.sh check                      # quick, read-only
scripts/network.sh deep                       # adds the 20-second load test
scripts/network.sh check --no-router          # Mac side only
scripts/network.sh check --json               # one JSON object
scripts/network.sh fix                        # dry run: every setting, old -> new
scripts/network.sh fix --only qos-adaptive        # dry run of one fix, with a code
scripts/network.sh fix --apply --confirm CODE     # after you say yes
scripts/network.sh rollback                   # list backups
scripts/network.sh rollback FILE              # dry run, with a code
scripts/network.sh rollback --apply --confirm CODE
scripts/network.sh watch --minutes 60 --every 5
```

`fix` reuses the last check if it is under 30 minutes old. Otherwise it runs a new one.

## Settings file

Optional: `~/.config/network-skill/config`, plain `NAME=value` lines. The file is read, never run.

```text
ROUTER_URL=http://192.168.50.1   # the ASUS default address; default: the Mac's default gateway
ROUTER_USER=admin                # default: the account of the Keychain item
PLAN_DOWN_MBPS=300               # your internet plan, to spot a slow line
PLAN_UP_MBPS=100
```

Backups go in `~/.config/network-skill/backups/`. The last check and `watch` logs go in `~/.local/state/network-skill/`.

## FAQ

**Does it work with other routers?** No. It speaks only the ASUS web API. The Mac-side checks work with any router, but there is nothing to read or fix on a router it cannot log in to.

**Does it work with Asuswrt-Merlin?** Yes. The fixes use only settings that stock firmware and Merlin share.

**Will it sign me out of the router's web page?** Yes. ASUS allows one admin session. The script logs out when it finishes.

**Does `deep` use data?** Yes, a few hundred MB, and it slows everyone's internet for about 20 seconds. Do not run it twice in a row.

**My Wi-Fi dropped during a fix.** Channel and DFS changes restart the Wi-Fi, and this Mac drops too. The script waits up to 150 seconds for the router to answer, reads the settings back, then measures again. If the Wi-Fi does not come back, connect with a cable or to 2.4 GHz and run the undo command it printed.

**The login was refused.** Update the Keychain item with `security add-generic-password -U -s asus-router -a <admin-username> -w` and run again. The script does not retry until the item changes, so the router does not lock you out.

**I replaced the router.** Delete `~/.config/network-skill/router-pin`; the skill will not send the login to a different router until you do.

**Does it send anything over the internet?** The checks ping 1.1.1.1 and 8.8.8.8, look up names, and `deep` runs Apple's `networkQuality`. Nothing is sent to the author or any other service. The router is reached on your own network.

## Uninstall

The skill installs nothing outside the folders you linked, plus its settings, backups and logs. Remove whichever you made. `rm -r` removes a symlink or a folder.

```bash
rm -r ~/.claude/skills/network ~/.codex/skills/network
rm -r ~/.local/share/network-skill       # the clone
rm -r ~/.config/network-skill            # settings and backups
rm -r ~/.local/state/network-skill       # last check and watch logs
security delete-generic-password -s asus-router   # the saved router login
```

## Repository

```text
skills/network/
  SKILL.md                  the skill: rules, steps, report format
  references/causes.md      every cause, how it is measured, its thresholds
  scripts/network.sh        check, deep, fix, rollback, watch
  scripts/router.sh         the ASUS web API: login, read, write allow-list
  scripts/mac.sh            read-only checks on this Mac
  scripts/diagnose.awk      facts to ranked causes and fixes
  scripts/parse.sh, lib.sh  parsers and shared helpers
tests/run.sh                test runner (see CONTRIBUTING.md)
```

## License

MIT. See [LICENSE](LICENSE).
