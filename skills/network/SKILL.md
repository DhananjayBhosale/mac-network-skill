---
name: network
description: Find out why a home network is slow and fix it safely, on a Mac with an ASUS router (stock Asuswrt or Asuswrt-Merlin). Use when the user runs /network, says the internet or Wi-Fi is slow, laggy or dropping, asks to check or tune the router, or asks about bufferbloat, Wi-Fi channels, QoS or DNS. Measures the Mac's Wi-Fi link, ping, DNS, VPN and busy apps; reads the router's settings, load, clients and log through its web API; ranks the likely causes with evidence; and changes router settings only after a dry run, the user's yes and a confirmation code, with a backup and an undo.
---

# Network

Find out why the network is slow, explain it in plain English, and fix it only with the user's yes. The scripts do the measuring and the changing. You run them, read their output, and talk to the user.

The scripts are in the `scripts/` folder next to this file. Below, `<skill folder>` means the folder that contains this `SKILL.md`; call the scripts by their full path. `references/causes.md` explains each finding and its thresholds. `references/asus-api.md` explains the router API, the safety checks before a login, and every setting a fix may touch.

## Rules that always apply

1. **Show first, change only after a yes.** Every router change starts as a dry run that lists each setting with its old and new value and prints a confirmation code. Run `--apply --confirm CODE` only after the user says yes to that list in this conversation. The code ties the yes to exactly the plan shown; a new dry run makes a new code. No answer means no change.
2. **Never ask for the router password in chat, never print it, never write it to a file.** The login lives in the macOS Keychain. If it is missing, give the user the Terminal command below and carry on with the Mac-side checks.
3. **Never** change Wi-Fi names or passwords, reset the router, flash firmware, open ports, turn on remote admin, or restart the router without a yes for that restart. The script cannot write those settings; do not work around it through the browser or any other way.
4. **Security features stay on unless the user names them.** `aiprotection-off` is offered only when the router's processor is overloaded, and runs only when the user asks for it by name after you have said what protection is lost.
5. **Warn before an interruption.** Say before you apply whether Wi-Fi restarts (this Mac drops too, for up to a minute) or the internet pauses. The `deep` check loads the line for about 20 seconds, which slows everyone's internet; say so before you run it.
6. **One router session at a time.** ASUS allows one admin login. Tell the user the check may sign them out of the router's web page.
7. **Report honestly.** Give measured numbers. Say what was not checked and why. Separate what was measured as slow from what only could cause slowness.

## Step 0: Settings

Optional file `~/.config/network-skill/config`, plain `NAME=value` lines (`#` starts a comment):

```text
ROUTER_URL=http://192.168.50.1
ROUTER_USER=admin
PLAN_DOWN_MBPS=300
PLAN_UP_MBPS=100
```

`ROUTER_URL` defaults to the Mac's default gateway (192.168.50.1 is the ASUS default address); `ROUTER_USER` to the account of the Keychain item; the plan speeds let the check spot a line that is slower than paid for.

The router login is the Keychain item with service `asus-router` and account = the admin username. The user creates it once in Terminal; `security` asks for the password:

```bash
security add-generic-password -s asus-router -a <admin-username> -w
```

Before sending the login, the script checks that the address is private, the page is an ASUS login page, and (after the first login) that it is the same router: same address, hardware address and login type, saved in `~/.config/network-skill/router-pin`. A router that was replaced shows as `other_router`; the report says which file to delete. On the first login the report names the router's model and hardware address: ask the user to confirm it is their router. If the hardware address cannot be read (`no_hwaddr`), the login is not sent.

## Step 1: Check (default, read-only, about 30 seconds)

```bash
<skill folder>/scripts/network.sh check          # add --json for one JSON object
```

Give the Bash call a 3-minute timeout. It measures the Mac (Wi-Fi signal, noise, channel and link rate; 40 pings each to the router, 1.1.1.1 and 8.8.8.8; DNS lookup times; interface errors; VPN, proxy and iCloud Private Relay; the apps moving the most data) and reads the router (firmware, processor, memory, uptime, internet status and current load, Wi-Fi settings per band, QoS, AiProtection and Traffic Analyzer, devices with weak signal, and counts of internet drops, radar events and disconnects in the last 24 hours of its log). Then it logs out.

Use `deep` instead when the user says it is slow under load, or when `check` finds nothing:

```bash
<skill folder>/scripts/network.sh deep
```

`deep` adds Apple's `networkQuality` test (download, upload, and latency under load, which shows bufferbloat), a 30-second ping series to catch short drops, and a Wi-Fi vs wired comparison when the Mac has both. Give it a 5-minute timeout.

If it is slow only at certain times, offer `watch`. It pings every second the whole time and writes one row per window; run it in the background:

```bash
<skill folder>/scripts/network.sh watch --minutes 60 --every 5
```

## Step 2: Report

Give the user the script's report, shortened only where it repeats. Keep its shape (the numbers below are made up):

```text
Your network is slow mainly because latency jumps when the line is busy (bufferbloat).

What was measured
  Wi-Fi at this Mac: 5 GHz channel 36, 80 MHz, 802.11ax; signal -50 dBm, 45 dB above the noise; link 1200 Mbps
  Router: RT-AX-EXAMPLE, firmware 3.0.0.6.102_00000 (stock), up 12 days; processor 34% busy, memory 61%; 14 devices online
  Speed: 100 Mbps down, 50 Mbps up; latency 20 ms idle, 130 ms when the line is busy

Causes, most likely first
  1. [strong] Latency jumps when the line is busy (bufferbloat)
     Evidence: ...
     What helps: ...
     Router fix: qos-adaptive

Could also matter (not measured as slow right now)
  ...

Router fixes (nothing has been changed)
  qos-adaptive: ...
     Gain: ...  Risk: ...  Interruption: ...
```

Lead with the headline sentence. It names only something measured as slow; when nothing was, it says so and lists what could make it slow at other times. Then the causes with their evidence, the risks, and the fixes with gain, risk and interruption. Add "Checked and fine" and "Not checked" briefly. A fix marked "Cannot apply yet" says why (for example, QoS waits for a deep check over a good Wi-Fi link). If the router login is missing, say what it would add and give the Keychain command.

## Step 3: Fix (only with a yes)

```bash
<skill folder>/scripts/network.sh fix                       # dry run of the default fixes
<skill folder>/scripts/network.sh fix --only qos-adaptive   # dry run of chosen fixes
<skill folder>/scripts/network.sh fix --apply --confirm CODE   # only after the yes
```

1. Run the dry run. Show the user each fix with its settings (old -> new), its interruption, gain and risk.
2. Ask one question: may I apply these? Name the fixes. Then wait.
3. After a clear yes, run `fix --apply --confirm CODE` with the code that dry run printed. It sends exactly the saved plan. If the user wants only some fixes, run a new dry run with `--only` first, show it, and use its code. A plan expires after 30 minutes.
4. Before sending, the script reads the live values. If any differs from the dry run's old value, it stops (exit 6) and changes nothing; run the dry run again. Otherwise it saves the old values to `~/.config/network-skill/backups/<time>.tsv` (and `.json`), applies, checks each setting (`CHANGED`, `NOT_CHANGED`, `UNVERIFIED`; exit 7 if any is not confirmed), and measures again. Show the before -> after table. Add `--deep-after` only if the user agrees to another 20-second load test.
5. Tell the user the undo command the script printed. It appears only once the backup exists.

Give `fix --apply` and `rollback --apply` a 10-minute timeout and run them in the foreground: a Wi-Fi restart, the wait for the router and the re-measure can take several minutes, and the `CHANGED` / `NOT_CHANGED` / `UNVERIFIED` lines are the only record of what happened.

`fix` reuses the last check if it is under 30 minutes old; otherwise it runs a new one. `qos-adaptive` needs a measured speed, so it needs a `deep` run first. `reboot` and `aiprotection-off` run only when named with `--only`; `reboot` is applied on its own.

Fixes the script never applies, but you should recommend when they fit: a firmware update (from the router's web page), moving the Mac or the router, a cable or a mesh node, turning off a VPN or iCloud Private Relay, and calling the internet provider with the numbers.

## Undo

```bash
<skill folder>/scripts/network.sh rollback                     # list backups
<skill folder>/scripts/network.sh rollback FILE                # dry run, live -> backup value, with a code
<skill folder>/scripts/network.sh rollback --apply --confirm CODE   # only after a yes
```

A rollback refuses a backup from a different router model, and takes its own backup first, so it can be undone too.

## Gotchas

- **The router may sign the user out of its web page.** ASUS allows one admin session; the script logs out when it finishes.
- **A refused login is never retried.** Two failures turn on the router's captcha and more lock the admin page. After one refusal the script stops trying until the Keychain item changes. Ask the user to fix it with `security add-generic-password -U -s asus-router -a <admin-username> -w`; do not loop.
- **A Wi-Fi restart cuts this Mac off too.** The script waits up to 150 seconds for the router to answer again, logs in once more to verify, then measures.
- **The Mac sees neighbours from where it sits.** The 2.4 GHz channel fix uses the Mac's scan of nearby networks; a device in another room may see a different picture. There is no 5 GHz channel fix: the router's automatic choice is kept.
- **`networkQuality` loads the whole line.** Run `deep` only with the user's agreement, and not twice in a row.
- **Adaptive QoS needs the Trend Micro terms accepted once** on the router's QoS page. The script says so instead of applying.
- **Merlin and stock firmware share these settings.** The fixes use only settings both have.
