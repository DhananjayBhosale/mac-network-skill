# shellcheck shell=bash disable=SC2034 # the variables set here are used by the scripts that source this file
# lib.sh - helpers shared by the network skill scripts. Source it; do not run it.
# It defines functions and variables only. It changes nothing.

NETWORK_SKILL_VERSION=0.1.0

NET_OS=${NETWORK_SKILL_OS:-$(uname -s)}
case "$NET_OS" in Darwin) IS_MAC=1 ;; *) IS_MAC=0 ;; esac
TAB=$(printf '\t')
# Plain C rules for sorting, character ranges and decimal points.
LC_ALL=C; export LC_ALL

have() {
  command -v "$1" >/dev/null 2>&1 || return 1
  # On macOS, /usr/bin/python3 is a stub that opens an installer window when the
  # Xcode command line tools are missing. Do not call it then.
  case "$(command -v "$1")" in
    /usr/bin/python3) [ "$(uname -s)" != Darwin ] || xcode-select -p >/dev/null 2>&1 || return 1 ;;
  esac
  return 0
}

is_uint() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }
is_num() { printf '%s' "$1" | grep -Eq '^-?[0-9]+(\.[0-9]+)?$'; }
die() { printf '%s\n' "$*" >&2; exit 2; }

# with_timeout SECONDS COMMAND... - run a command, stop it after SECONDS.
# Returns the command's exit status (143 when it was stopped).
with_timeout() {
  _t=$1; shift
  "$@" & _cmd=$!
  (
    trap - EXIT
    trap 'kill "$_sleep" 2>/dev/null; exit 0' TERM
    sleep "$_t" & _sleep=$!
    wait "$_sleep"
    pkill -TERM -P "$_cmd" 2>/dev/null
    kill "$_cmd" 2>/dev/null
  ) >/dev/null 2>&1 &
  _watch=$!
  wait "$_cmd" 2>/dev/null; _rc=$?
  kill "$_watch" 2>/dev/null; wait "$_watch" 2>/dev/null
  return "$_rc"
}

# ---------------------------------------------------------------- locations
abs_or() { case "${1:-}" in /?*) printf '%s' "${1%/}" ;; *) printf '%s' "$2" ;; esac; }
set_paths() {
  CONFIG_DIR="$(abs_or "${XDG_CONFIG_HOME:-}" "$HOME/.config")/network-skill"
  STATE_DIR="$(abs_or "${XDG_STATE_HOME:-}" "$HOME/.local/state")/network-skill"
  BACKUP_DIR="$CONFIG_DIR/backups"
  CONFIG_FILE="$CONFIG_DIR/config"
}

# load_config - read ROUTER_URL, ROUTER_USER, PLAN_DOWN_MBPS and PLAN_UP_MBPS from
# the config file. Only those names are read; the file is never executed.
load_config() {
  [ -f "$CONFIG_FILE" ] || return 0
  while IFS='=' read -r _k _v || [ -n "$_k" ]; do
    # Drop a trailing "# comment", surrounding spaces and quotes.
    _k=$(printf '%s' "$_k" | tr -d ' \t')
    _v=$(printf '%s' "${_v%%#*}" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e "s/^[\"']//" -e "s/[\"']\$//")
    case "$_k" in
      ROUTER_URL) [ -n "${ROUTER_URL:-}" ] || ROUTER_URL=$_v ;;
      ROUTER_USER) [ -n "${ROUTER_USER:-}" ] || ROUTER_USER=$_v ;;
      PLAN_DOWN_MBPS) [ -n "${PLAN_DOWN_MBPS:-}" ] || PLAN_DOWN_MBPS=$_v ;;
      PLAN_UP_MBPS) [ -n "${PLAN_UP_MBPS:-}" ] || PLAN_UP_MBPS=$_v ;;
    esac
  done < "$CONFIG_FILE"
}

# ------------------------------------------------------------------ facts
# Facts are "key<TAB>value" lines. fact KEY VALUE appends one to $FACTS.
clean_field() {
  _v=${1//$'\t'/ }
  _v=${_v//$'\n'/ }
  printf '%s' "${_v//$'\r'/ }"
}
fact() { printf '%s\t%s\n' "$1" "$(clean_field "${2:-}")" >> "$FACTS"; }
# get KEY [FILE] - print the last value of KEY.
get() { awk -F'\t' -v k="$1" '$1==k{v=$2; f=1} END{if (f) print v}' "${2:-$FACTS}"; }

# ------------------------------------------------------------------- JSON
json_str() { printf '%s\n' "$(clean_field "$1")" | json_awk_str | tr -d '\n'; }
json_awk_str() {
  awk 'BEGIN{ for (i = 1; i < 32; i++) ctl[sprintf("%c", i)] = sprintf("\\u%04x", i) }
  { s = $0; out = ""
    for (i = 1; i <= length(s); i++) { c = substr(s, i, 1)
      if (c == "\\") out = out "\\\\"; else if (c == "\"") out = out "\\\""; else if (c in ctl) out = out ctl[c]; else out = out c }
    printf "\"%s\"\n", out }'
}
# json_array FILE "name:type ..." - tab-separated rows as a JSON array of objects.
# Types: s string, n number (empty = null).
json_array() {
  if [ ! -s "$1" ]; then printf '[]'; return 0; fi
  awk -F'\t' -v spec="$2" '
  BEGIN { n = split(spec, f, " ")
          for (i = 1; i <= n; i++) { split(f[i], p, ":"); name[i] = p[1]; typ[i] = p[2] }
          for (i = 1; i < 32; i++) ctl[sprintf("%c", i)] = sprintf("\\u%04x", i)
          printf "[" }
  function esc(s,   i, c, out) { out = ""
    for (i = 1; i <= length(s); i++) { c = substr(s, i, 1)
      if (c == "\\") out = out "\\\\"; else if (c == "\"") out = out "\\\""; else if (c in ctl) out = out ctl[c]; else out = out c }
    return "\"" out "\"" }
  { printf "%s{", (NR > 1 ? "," : "")
    for (i = 1; i <= n; i++) {
      v = $i
      if (typ[i] == "n") v = (v ~ /^-?[0-9]+(\.[0-9]+)?$/) ? v : "null"
      else v = esc(v)
      printf "%s\"%s\":%s", (i > 1 ? "," : ""), name[i], v }
    printf "}" }
  END { printf "]" }' "$1"
}
# json_object FILE - "key<TAB>value" lines as one flat JSON object (values are strings).
json_object() {
  if [ ! -s "$1" ]; then printf '{}'; return 0; fi
  awk -F'\t' '
  BEGIN { for (i = 1; i < 32; i++) ctl[sprintf("%c", i)] = sprintf("\\u%04x", i); printf "{" }
  function esc(s,   i, c, out) { out = ""
    for (i = 1; i <= length(s); i++) { c = substr(s, i, 1)
      if (c == "\\") out = out "\\\\"; else if (c == "\"") out = out "\\\""; else if (c in ctl) out = out ctl[c]; else out = out c }
    return "\"" out "\"" }
  !($1 in seen) { order[++n] = $1; seen[$1] = 1 }
  { val[$1] = substr($0, length($1) + 2) }
  END { for (i = 1; i <= n; i++) printf "%s%s:%s", (i > 1 ? "," : ""), esc(order[i]), esc(val[order[i]]); printf "}" }' "$1"
}

# json_flatten FILE - print every scalar in a JSON document as "path<TAB>value",
# with path parts joined by ".". Uses jq, then python3, then a plain reader that
# only understands flat {"key":"value"} objects (enough for nvram reads).
json_flatten() {
  # NETWORK_SKILL_JSON=jq|python3|plain forces one reader (for the tests).
  _jr=${NETWORK_SKILL_JSON:-auto}
  if { [ "$_jr" = auto ] || [ "$_jr" = jq ]; } && have jq; then
    jq -r 'paths(scalars) as $p | [($p | map(tostring) | join(".")), (getpath($p) | tostring)] | @tsv' "$1" 2>/dev/null && return 0
  fi
  if { [ "$_jr" = auto ] || [ "$_jr" = python3 ]; } && have python3; then
    python3 -I -c '
import json, sys
def walk(o, p):
    if isinstance(o, dict):
        for k, v in o.items(): walk(v, p + [str(k)])
    elif isinstance(o, list):
        for i, v in enumerate(o): walk(v, p + [str(i)])
    elif o is not None:
        s = str(o).lower() if isinstance(o, bool) else str(o)
        s = s.replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n").replace("\r", "\\r")
        print(".".join(p) + "\t" + s)
try:
    walk(json.load(open(sys.argv[1], encoding="utf-8", errors="replace")), [])
except Exception:
    sys.exit(1)
' "$1" && return 0
  fi
  # Plain reader: "key":"value" pairs, one level only.
  tr -d '\n' < "$1" | grep -oE '"[^"]+"[[:space:]]*:[[:space:]]*"[^"]*"' |
    sed -E 's/^"([^"]+)"[[:space:]]*:[[:space:]]*"([^"]*)"$/\1\t\2/'
}

# ------------------------------------------------------------- formatting
# round N - nearest whole number; empty stays empty.
round() { is_num "${1:-}" && awk -v n="$1" 'BEGIN{printf "%d", (n < 0 ? n - 0.5 : n + 0.5)}'; }
