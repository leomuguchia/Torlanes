#!/usr/bin/env bash
# shellcheck disable=SC2034
# Smoke tests. No root, Tor or systemd needed: they check syntax, the CLI shell,
# and the pure functions (rendering, config generation) with fake pool data.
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

printf '\n  %s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
