# Contributing

Bug reports and pull requests are welcome. This skill changes settings on other people's routers, so every change is judged first on safety.

## Before you open a pull request

```bash
shellcheck skills/network/scripts/*.sh tests/*.sh
tests/run.sh
TEST_BASH=/bin/bash /bin/bash tests/run.sh   # macOS: the system bash is 3.2
```

CI runs the same checks on macOS and Ubuntu.

## Adding a router fix

A fix belongs in `diagnose.awk` only if all of this is true:

1. It changes settings that both stock Asuswrt and Asuswrt-Merlin have.
2. It can be undone from a backup of the old values.
3. It is not a Wi-Fi name or password, admin access, a port, remote access, firmware or a reset. These stay off the allow-lists for good.
4. It does not turn off a security feature, unless it is `named_only` and the dry run says what is lost.

Then:

- Add every key it writes to `WRITE_KEYS` in `scripts/router.sh`, and every service it restarts to `WRITE_SERVICES`.
- Check that each value passes the value regex in `apply_plan` (`^[A-Za-z0-9./:_-]{0,64}$`). Do not loosen the regex for one fix.
- Add every key to `READ_KEYS`, so the backup can hold its old value. `apply` refuses to run when it cannot read the current value of a key.
- Describe the fix in `fixdef` with its gain, its risk and its interruption, in plain words.
- Add tests for the dry run and for `fix --apply --confirm CODE`, including a case where the router refuses the change and one where the live value changed after the dry run.
- Add a row to `skills/network/references/causes.md` and to the fix table in `README.md`, and a line to `CHANGELOG.md`.

## Fixtures

Tests run against recorded router and Mac output in `tests/fixtures/`.

**Never commit a real capture.** Redact before you save a fixture:

- MAC addresses
- IP addresses, except documentation ranges (`192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`) and private example addresses such as `192.168.50.1` (the ASUS default address)
- network names (SSIDs)
- device names and nicknames
- WAN addresses and your provider's name servers
- serial numbers, account names and anything else that identifies a person or a home

Real captures go in `tests/fixtures/live/` or end in `.capture`. Both are ignored by git. Never put the router password in a fixture, an issue or a log.

## Test hooks

The tests never touch a real router or your real files. They use shims and these variables:

| Variable | Effect |
|---|---|
| `NETWORK_SKILL_OS` | `Darwin` or `Linux`: apply that system's rules on any machine. |
| `NETWORK_SKILL_JSON` | `jq`, `python3` or `plain`: force one JSON reader, so all three are tested. |
| `NETWORK_SKILL_TEST` | `1`: `watch` uses 3 quick pings per window instead of a full window. |
| `NETWORK_SKILL_NOW` | `"Y m d H M S"`: the clock the router log window is counted from. |
| `ROUTER_WAIT`, `ROUTER_SETTLE`, `ROUTER_DROP_WAIT`, `ROUTER_SAMPLE` | Seconds `router.sh` waits for the router and samples its load; the tests set them near 0. |
| `TEST_BASH` | The bash that runs the scripts under test. |

## Style

- Bash that runs on macOS's bash 3.2: no associative arrays, no `mapfile`, no `${var,,}`.
- The router password is never printed, written to a file or passed on a command line.
- `check` and `deep` are read-only. Only `router.sh apply` writes to the router.
- Plain, short messages.
