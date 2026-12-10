# Changelog

## Unreleased

### Fixed
- Router processor, memory, internet load and control channels were never read on real hardware: the router's answers for these are not valid JSON. They are now read as text, with no JSON reader needed. Found on the first live run against a real router.
- The report no longer prints empty router values ("processor % busy").
- Lost pings while the line is nearly full are no longer blamed on the provider as a strong cause.

## 0.1.0 - 2026-12-09

First release.

### Added
- `network` skill: finds out why a home network is slow and fixes it, for a Mac plus an ASUS router (stock Asuswrt or Asuswrt-Merlin).
- `scripts/network.sh` with `check` (read-only, about 30 seconds), `deep` (adds Apple's `networkQuality` load test, a 30-second ping series and a Wi-Fi vs wired comparison), `fix`, `rollback` and `watch`. `--json` prints one JSON object.
- `scripts/mac.sh`: Wi-Fi signal, noise, channel and link rate, ping to the router and the internet, DNS lookup times, interface errors, VPN, proxy, iCloud Private Relay and the busiest apps.
- `scripts/router.sh`: reads firmware, CPU, memory, uptime, internet status and load, Wi-Fi settings, QoS, AiProtection, Traffic Analyzer, connected devices and the system log through the router's web API. Handles the older `login.cgi` and the newer `login_v2.cgi` challenge login. Router login comes from the macOS Keychain.
- `scripts/diagnose.awk`: ranks 29 findings with evidence, split into symptoms (measured as slow now) and risks (could cause slowness), and offers seven router fixes (`qos-adaptive`, `traffic-analyzer-off`, `no-dfs`, `channel-2g`, `dns-cloudflare`, `reboot`, `aiprotection-off`).
- Safety: a dry run saves the plan and prints a confirmation code; `--apply --confirm CODE` sends exactly that plan, and stops if a live value changed since. Allow-listed router settings and services; a readable `.tsv` backup (plus `.json`) before every change; a read-back after every change; `rollback` from a backup with a model check. The login goes only to a private address with an ASUS login page and, after the first login, only to the same router (address, hardware address and login type pinned). A refused login is never retried until the Keychain item changes.
- Optional settings file `~/.config/network-skill/config` (`ROUTER_URL`, `ROUTER_USER`, `PLAN_DOWN_MBPS`, `PLAN_UP_MBPS`).
- `references/causes.md`: every finding, its thresholds and scores. `references/asus-api.md`: the router API, the checks before a login, and every setting a fix may write.
- Test suite (`tests/run.sh`) with shims and redacted fixtures. GitHub Actions runs ShellCheck and the tests on macOS and Ubuntu.
- README, CONTRIBUTING and a Claude Code plugin manifest.
