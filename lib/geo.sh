# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# geo.sh - exit country filter: saved state, validation, geoip lookups
# Sourced by bin/torlanes; not meant to be run directly.

country_file() { echo "${STATE_DIR}/country"; }

# Saved filter as "us,de", or empty when off
get_country() { cat "$(country_file)" 2>/dev/null || true; }

save_country() {
  if [ -n "${1:-}" ]; then mkdir -p "$STATE_DIR"; echo "$1" > "$(country_file)"
  else rm -f "$(country_file)"; fi
}

# "US, de" -> "us,de"; off|any|none|all -> empty. Dies on bad input.
parse_country() {
  local raw=${1,,} cc parts=() out=() IFS
  raw=${raw// /}
  case "$raw" in off|any|none|all|"") echo; return 0 ;; esac
  [ -r "$GEOIP" ] || die "geoip db not found at $GEOIP (sudo apt install tor-geoipdb)"
  IFS=, read -ra parts <<<"$raw"
  for cc in "${parts[@]}"; do
    [[ "$cc" =~ ^[a-z]{2}$ ]] || die "bad country code '$cc' (two letters, e.g. us,de,gb)"
    [ "$cc" != uk ] || die "use gb for the United Kingdom (uk is not a real exit country)"
    grep -qi ",${cc}\$" "$GEOIP" || die "unknown country code '$cc'"
    out+=( "$cc" )
  done
  IFS=,; echo "${out[*]}"
}

# torrc exit lines for port $1: its spread-mode bucket if it has one, else the country filter
exit_nodes_torrc() {
  local b c
  b=$(bucket_get "${1:-}")
  if [ -n "$b" ]; then printf 'ExitNodes %s\nStrictNodes 1\n' "$b"; return 0; fi
  c=$(get_country)
  [ -n "$c" ] || return 0
  printf 'ExitNodes %s\nStrictNodes 1\n' "$(sed 's/[a-z][a-z]/{&}/g' <<<"$c")"
}

# stdin: IPv4 per line. stdout: "ip cc" (?? when unknown). Binary search over Tor's geoip.
geo_lookup() {
  if [ ! -r "$GEOIP" ]; then
    while read -r ip; do echo "$ip ??"; done
    return 0
  fi
  awk -F, '
    NR == FNR { if ($0 ~ /^[0-9]/) { n++; lo[n] = $1 + 0; hi[n] = $2 + 0; cc[n] = tolower($3) } next }
    { split($1, a, "."); v = ((a[1] * 256 + a[2]) * 256 + a[3]) * 256 + a[4]
      l = 1; h = n; r = "??"
      while (l <= h) { m = int((l + h) / 2); if (v < lo[m]) h = m - 1; else if (v > hi[m]) l = m + 1; else { r = cc[m]; break } }
      print $1, r }
  ' "$GEOIP" -
}

# stdin: IPv4s -> "US x4  DE x2"
geo_summary() {
  geo_lookup | awk '{ c[toupper($2)]++ } END { for (k in c) print c[k], k }' \
    | sort -rn | head -6 \
    | awk '{ printf "%s%s x%s", (NR > 1 ? "  " : ""), $2, $1 } END { print "" }'
}

consensus_file() { ls -t "${TOR_DATA}"/*/cached-microdesc-consensus 2>/dev/null | head -1 || true; }

# Exit relays (Exit, Fast, not BadExit) in the given countries, from the cached consensus.
# Prints -1 when no consensus is readable.
country_exits() {
  local f; f=$(consensus_file)
  if [ -z "$f" ] || [ ! -r "$f" ]; then echo -1; return 0; fi
  awk '/^r /{ ip = $6 }
       /^s /{ if (ip != "" && $0 ~ / Exit( |$)/ && $0 !~ /BadExit/ && $0 ~ / Fast( |$)/) print ip; ip = "" }' "$f" \
    | geo_lookup \
    | awk -v want=",$1," 'index(want, "," $2 ",") { n++ } END { print n + 0 }'
}

# report_exits <cc-list> <instances>
report_exits() {
  local cnt; cnt=$(country_exits "$1")
  if   [ "$cnt" -lt 0 ];   then info "exit count not available yet (no cached consensus)"
  elif [ "$cnt" -eq 0 ];   then warn "no exits in ${1^^} right now, circuits will fail. Run: sudo $PROG country off"
  elif [ "$cnt" -lt "$2" ]; then warn "only ${cnt} exit(s) in ${1^^} for ${2} instances: expect repeated IPs"
  else ok "${cnt} exits available in ${1^^}"; fi
}
