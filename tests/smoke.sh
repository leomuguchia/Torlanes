#!/usr/bin/env bash
# shellcheck disable=SC2034
# Smoke tests. No root, Tor or systemd needed: they check syntax, the CLI shell,
# and the pure functions (rendering, config generation, geo lookups) with fake data.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
export NO_COLOR=1 LANG=C LC_ALL=C
pass=0; fail=0

ck() {   # ck <name> <shell expression evaluated in this shell>
  local name=$1; shift
  if eval "$*" >/dev/null 2>&1; then pass=$((pass + 1)); printf '  ok    %s\n' "$name"
  else fail=$((fail + 1)); printf '  FAIL  %s\n' "$name"; fi
}

for f in "$ROOT"/bin/torlanes "$ROOT"/lib/*.sh "$ROOT"/install.sh; do
  ck "syntax: ${f#"$ROOT"/}" bash -n "$f"
done

# Load every function without running main
# shellcheck source=/dev/null
. "$ROOT/bin/torlanes"
set +e

ck "version"            '"$ROOT/bin/torlanes" --version | grep -q "^torlanes "'
ck "help exits 0"       '"$ROOT/bin/torlanes" help'
ck "unknown cmd fails"  '! "$ROOT/bin/torlanes" nonsense'
if [ "$(id -u)" -ne 0 ]; then
  ck "up refuses non-root" '[[ "$("$ROOT/bin/torlanes" up 3 2>&1 || true)" == *"run with sudo"* ]]'
fi

ck "ctrl_port math"     '[ "$(ctrl_port 9055)" = 9155 ]'
ck "bar width"          '[ "$(bar 5 10 10 | wc -m)" -eq 10 ]'

# Fake pool: 2 ready, 1 failed, 1 still bootstrapping
collect_status() { S_PORTS=(9050 9051 9052 9053); S_STATE=(active active failed active); S_PCT=(100 100 0 40); }
collect_status
out=$(render_status 0)
ck "heatmap counts ready"          'grep -q "ready 2" <<<"$out"'
ck "heatmap counts bootstrapping"  'grep -q "bootstrapping 1" <<<"$out"'
ck "heatmap counts down"           'grep -q "down 1" <<<"$out"'

LB_CFG=$(mktemp)
write_lb_cfg 9000 127.0.0.1
ck "lb config: only ready instances" '[ "$(grep -c "^    server " "$LB_CFG")" -eq 2 ]'
ck "lb config: skips failed"         '! grep -q "t9052" "$LB_CFG"'
ck "lb config: skips bootstrapping"  '! grep -q "t9053" "$LB_CFG"'
ck "lb config: metadata parses"      '[ "$(lb_get port)" = 9000 ] && [ "$(lb_get backends)" = 2 ]'
rm -f "$LB_CFG"

# Geo: fake geoip (8.8.8.0/24 US, 1.0.0.0/24 AU, 3.0.0.0/24 DE)
tmp=$(mktemp -d)
GEOIP="$tmp/geoip"
printf '%s\n' '# fake' '16777216,16777471,AU' '50331648,50331903,DE' '134744064,134744319,US' > "$GEOIP"
STATE_DIR="$tmp/state"; INST_BASE="$tmp/inst"; TOR_DATA="$tmp/data"
mkdir -p "$INST_BASE/9050" "$TOR_DATA/9050"

ck "geo: us lookup"       '[ "$(echo 8.8.8.8 | geo_lookup)" = "8.8.8.8 us" ]'
ck "geo: au lookup"       '[ "$(echo 1.0.0.5 | geo_lookup)" = "1.0.0.5 au" ]'
ck "geo: unknown is ??"   '[ "$(echo 9.9.9.9 | geo_lookup)" = "9.9.9.9 ??" ]'
ck "geo: summary counts"  '[ "$(printf "8.8.8.8\n8.8.8.9\n1.0.0.5\n" | geo_summary)" = "US x2  AU x1" ]'

ck "country: normalizes"        '[ "$(parse_country "US, de")" = "us,de" ]'
ck "country: off is empty"      '[ -z "$(parse_country off)" ]'
ck "country: rejects bad code"  '! (parse_country u1)'
ck "country: rejects unknown"   '! (parse_country zz)'
ck "country: rejects uk"        '! (parse_country uk)'

save_country "us,de"
ck "country: saved"             '[ "$(get_country)" = "us,de" ]'
write_torrc 9050
ck "torrc: ExitNodes written"   'grep -qx "ExitNodes {us},{de}" "$INST_BASE/9050/torrc"'
ck "torrc: StrictNodes on"      'grep -qx "StrictNodes 1" "$INST_BASE/9050/torrc"'
ck "torrc: isolates SOCKS auth" 'grep -q "IsolateSOCKSAuth" "$INST_BASE/9050/torrc"'
ck "torrc: unchanged rewrite"   '! write_torrc 9050'
save_country ""
ck "torrc: filter removed"      'write_torrc 9050 && ! grep -q "ExitNodes" "$INST_BASE/9050/torrc"'

cat > "$TOR_DATA/9050/cached-microdesc-consensus" <<'EOT'
r a AAAA 2026-01-01 00:00:00 8.8.8.8 9001 0
s Exit Fast Running Valid
r b BBBB 2026-01-01 00:00:00 8.8.8.9 9001 0
s Exit BadExit Fast
r c CCCC 2026-01-01 00:00:00 1.0.0.5 9001 0
s Exit Fast Valid
r d DDDD 2026-01-01 00:00:00 8.8.8.10 9001 0
s Fast Guard
EOT
ck "exits: counts one country"  '[ "$(country_exits us)" = 1 ]'
ck "exits: counts a list"       '[ "$(country_exits us,au)" = 2 ]'
ck "exits: none in country"     '[ "$(country_exits de)" = 0 ]'

# Gateway ports file: only ready instances (collect_status faked earlier: 9050 9051 ready)
GW_PORTS="$tmp/gateway.ports"
ck "gateway ports: counts ready"   '[ "$(write_gw_ports)" = 2 ]'
ck "gateway ports: file content"   '[ "$(tr "\n" " " < "$GW_PORTS")" = "9050 9051 " ]'

# Spread mode: fake consensus with one heavy subnet
cat > "$TOR_DATA/9050/cached-microdesc-consensus" <<'EOT'
r a AAAA 2026-01-01 00:00:00 8.8.8.8 9001 0
s Exit Fast Running Valid
w Bandwidth=900
r b BBBB 2026-01-01 00:00:00 8.8.8.9 9001 0
s Exit Fast Running Valid
w Bandwidth=800
r c CCCC 2026-01-01 00:00:00 1.0.0.5 9001 0
s Exit Fast Running Valid
w Bandwidth=50
r d DDDD 2026-01-01 00:00:00 3.0.0.5 9001 0
s Exit Fast Running Valid
w Bandwidth=40
r e EEEE 2026-01-01 00:00:00 3.0.0.9 9001 0
s Fast Guard Running
w Bandwidth=9999
EOT
ck "exit ips: heaviest first"          '[ "$(exit_ips | awk "{print \$1}" | tr "\n" " ")" = "8.8.8.8 8.8.8.9 1.0.0.5 3.0.0.5 " ]'
save_country "au,de"
ck "exit ips: honours country filter"  '[ "$(exit_ips | awk "{print \$1}" | tr "\n" " ")" = "1.0.0.5 3.0.0.5 " ]'
save_country ""
ck "pack: heavy subnet stays alone"    '[ "$(exit_ips | pack_buckets 2 | head -1)" = "b1 8.8.8.0/24" ]'
ck "pack: rest share a bucket"         '[ "$(exit_ips | pack_buckets 2 | tail -1)" = "b2 1.0.0.0/24,3.0.0.0/24" ]'
ck "pack: splits a /24 by address"     '[ "$(exit_ips | pack_buckets 4 | head -2 | tr "\n" ";")" = "8.8.8.0/24 8.8.8.8;8.8.8.0/24 8.8.8.9;" ]'
ck "pack: capped at distinct addresses" '[ "$(exit_ips | pack_buckets 10 | wc -l)" -eq 4 ]'
mkdir -p "$INST_BASE/9051" "$INST_BASE/9052" "$INST_BASE/9053"
ck "buckets: ignored when off"        'write_buckets && [ -z "$(bucket_get 9050)" ]'
mkdir -p "$STATE_DIR"; printf 'wait=10\nmax_waiting=100\nidle=300\n' > "$(spread_conf)"
ck "buckets: one per instance"          'write_buckets && [ "$(bucket_count)" -eq 4 ]'
ck "buckets: split /24 shares group"  '[ "$(group_get 9050)" = "$(group_get 9051)" ]'
mkdir -p "$INST_BASE/9054"; write_buckets
ck "buckets: none for surplus port"   '[ -z "$(bucket_get 9054)" ]'
write_torrc 9050
ck "torrc: bucket overrides filter"   'grep -qx "ExitNodes 8.8.8.8" "$INST_BASE/9050/torrc"'
ck "gateway ports: with group"        '[ "$(write_gw_ports)" = 2 ] && grep -qx "9050 8.8.8.0/24" "$GW_PORTS"'
ck "usable counts"                    '[ "$(usable_counts)" = "spread=1 neighbors=2" ]'
ck "gateway flags: exclusive"         '[[ "$(gw_extra_args)" == " --exclusive --wait 10 --max-waiting"* ]]'
rm -f "$(spread_conf)"; bucket_clear
ck "gateway flags: none when off"     '[ -z "$(gw_extra_args)" ]'
printf '8.8.8.1\n8.8.8.2\n8.8.8.3\n1.0.0.1\nERR\n' > "$tmp/ips"
ck "report: distinct /24s"            '[[ "$(subnet_report "$tmp/ips")" == *"2/4"* ]]'
ck "report: busiest share"            '[[ "$(subnet_report "$tmp/ips")" == *"8.8.8.0/24  75%"* ]]'
rm -rf "$INST_BASE/9051" "$INST_BASE/9052" "$INST_BASE/9053" "$INST_BASE/9054"

# lb is legacy and cannot share a port with the gateway
gateway_enabled() { return 0; }
gw_get() { echo 9000; }
ck "lb conflicts with gateway port" 'lb_port_conflict 9000'
ck "lb ok on a different port"      '! lb_port_conflict 9001'
gateway_enabled() { return 1; }
ck "lb ok when gateway is off"      '! lb_port_conflict 9000'
unset -f gateway_enabled gw_get
ck "lb help says legacy"            '[[ "$("$ROOT/bin/torlanes" lb 2>&1 || true)" == *"Legacy: removed in 2.0"* ]]'
ck "lb help mentions port clash"    '[[ "$("$ROOT/bin/torlanes" lb 2>&1 || true)" == *"cannot share a port"* ]]'

# Versioning
ck "ver_gt: newer minor"           'ver_gt 1.2.0 1.1.0'
ck "ver_gt: not equal"             '! ver_gt 1.1.0 1.1.0'
ck "ver_gt: older"                 '! ver_gt 1.0.9 1.1.0'
ck "ver_gt: double digits"         'ver_gt 1.10.0 1.9.0'
ck "ver_gt: legacy 1.0 vs 1.1.0"   'ver_gt 1.1.0 1.0'
ck "tag_from_json: strips v"       '[ "$(printf "{\n  \"tag_name\": \"v1.4.2\",\n  \"name\": \"x\"\n}" | tag_from_json)" = 1.4.2 ]'
ck "VERSION is semver"             '[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]'
ck "CHANGELOG has this version"    'grep -q "^## \[$VERSION\]" "$ROOT/CHANGELOG.md"'

# Unique-identity test with a stubbed curl: unique usernames get distinct IPs, no username shares one
curl() {
  local px="" a
  while [ $# -gt 0 ]; do if [ "$1" = -x ]; then px=$2; shift; fi; shift; done
  if [[ "$px" == *"@"* ]]; then echo "8.8.8.$(( (RANDOM % 200) + 1 ))"; else echo 8.8.8.250; fi
}
existing() { echo 9050; }
lb_enabled() { return 1; }
res=$(test_unique 8 2>&1)
ck "unique: shared identity runs"  'grep -q "Same identity" <<<"$res"'
ck "unique: reports both modes"    'grep -q "Unique SOCKS username" <<<"$res"'
ck "unique: shared gives 1 IP"     '[ "$(awk "/Same identity/{f=1} f&&/Distinct IPs/{print \$NF; exit}" <<<"$res")" = "1/8" ]'
unset -f curl existing lb_enabled

# Gateway port wait
ck "gw_wait_port: true when listening"   '( ss() { echo LISTEN; }; gw_wait_port 9000 3 )'
ck "gw_wait_port: false on timeout"      '( ss() { :; }; sleep() { :; }; ! gw_wait_port 9000 3 )'

# Doctor: read-only, always exits 0, warns on trouble
printf 'MemAvailable: 1048576 kB\n' > "$tmp/meminfo"
printf 'ID=ubuntu\nPRETTY_NAME="Ubuntu 24.04"\n' > "$tmp/osr"
dout=$( existing() { :; }; ss() { :; }; OS_RELEASE="$tmp/osr"; MEMINFO="$tmp/meminfo"; cmd_doctor 2>&1 ); drc=$?
ck "doctor: exits 0"                     '[ "$drc" -eq 0 ]'
ck "doctor: host section"                'grep -q "This machine" <<<"$dout"'
ck "doctor: reads the OS"                'grep -q "Ubuntu 24.04" <<<"$dout"'
ck "doctor: RAM estimate"                'grep -q "room for about 13" <<<"$dout"'
ck "doctor: no pool is not a failure"    'grep -q "no pool yet" <<<"$dout"'
dout2=$( existing() { :; }; ss() { echo LISTEN; }; cmd_doctor 2>&1 ); drc2=$?
ck "doctor: warns on a busy port"        '[ "$drc2" -eq 0 ] && grep -q "already used by something else" <<<"$dout2"'
ck "doctor: counts warnings"             'grep -q "warning(s) above" <<<"$dout2"'
ck "port_owned: own instance"            '( existing() { echo 9050; }; port_owned 9050 && port_owned 9150 && ! port_owned 9999 )'
dout3=$( existing() { :; }; ss() { :; }; cmd_doctor --bogus 2>&1 ); drc3=$?
ck "doctor: bad flag is a usage error"   '[ "$drc3" -ne 0 ]'

# Code samples in the docs must at least parse
docs_blocks() {   # docs_blocks <lang> <ext>: write each fenced block of that language to $tmp/docs
  mkdir -p "$tmp/docs"
  for f in "$ROOT/README.md" "$ROOT/docs/USAGE.md"; do
    awk -v lang="$1" -v ext="$2" -v dir="$tmp/docs" -v base="$(basename "$f" .md)" '
      $0 == "```" lang { n++; out = sprintf("%s/%s-%s-%d.%s", dir, base, lang, n, ext); on = 1; next }
      /^```/ { on = 0 }
      on { print > out }' "$f"
  done
}
docs_blocks python py
pyok=1; for f in "$tmp"/docs/*.py; do [ -e "$f" ] || continue; python3 -m py_compile "$f" 2>/dev/null || { pyok=0; echo "    bad python: $f"; }; done
ck "docs: python samples parse"          '[ "$pyok" = 1 ]'
if command -v node >/dev/null 2>&1; then
  docs_blocks js mjs
  jsok=1; for f in "$tmp"/docs/*.mjs; do [ -e "$f" ] || continue; node --check "$f" 2>/dev/null || { jsok=0; echo "    bad js: $f"; }; done
  ck "docs: js samples parse"            '[ "$jsok" = 1 ]'
fi

rm -rf "$tmp"
printf '\n  %s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
