# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# doctor.sh - one read-only check: this machine, the pool, the gateway, and (--live) real traffic
# Sourced by bin/torlanes; not meant to be run directly. Never changes anything, never fails on a warning.

OS_RELEASE=${OS_RELEASE:-/etc/os-release}
MEMINFO=${MEMINFO:-/proc/meminfo}
MB_PER_INSTANCE=75   # rough Tor instance footprint

D_WARN=0
d_ok()   { ok "$*"; }
d_warn() { warn "$*"; D_WARN=$(( D_WARN + 1 )); }
d_head() { printf '\n  %s%s%s\n' "$B" "$1" "$X"; }

port_listening() { [ -n "$(ss -H -tln "sport = :$1" 2>/dev/null)" ]; }

# true when the port belongs to our own pool, gateway or lb
port_owned() {
  local p=$1 q
  for q in $(existing); do
    if [ "$p" = "$q" ] || [ "$p" = "$(ctrl_port "$q")" ]; then return 0; fi
  done
  if gateway_enabled && [ "$p" = "$(gw_get port)" ]; then return 0; fi
  if lb_enabled && [ "$p" = "$(lb_get port)" ]; then return 0; fi
  return 1
}

doctor_host() {
  local id like pretty svc busy=() kb cap gb n bad=0 p
  d_head "This machine"
  id=$(sed -n 's/^ID=//p' "$OS_RELEASE" 2>/dev/null | tr -d '"' | head -1 || true)
  like=$(sed -n 's/^ID_LIKE=//p' "$OS_RELEASE" 2>/dev/null | tr -d '"' | head -1 || true)
  pretty=$(sed -n 's/^PRETTY_NAME=//p' "$OS_RELEASE" 2>/dev/null | tr -d '"' | head -1 || true)
  case " ${id:-unknown} ${like} " in
    *" debian "*|*" ubuntu "*) d_ok "OS: ${pretty:-$id}" ;;
    *) d_warn "OS: ${pretty:-unknown}. torlanes targets Debian and Ubuntu (apt, tor-instance-create)" ;;
  esac
  if [ -d /run/systemd/system ]; then d_ok "systemd is running"; else d_warn "systemd not detected: instances run as tor@PORT services"; fi

  if command -v tor >/dev/null 2>&1; then
    d_ok "tor $(tor --version 2>/dev/null | head -1 | sed -n 's/.*version \([0-9.]*[0-9]\).*/\1/p')"
    command -v tor-instance-create >/dev/null 2>&1 || d_warn "tor-instance-create missing (needs the Debian or Ubuntu 'tor' package)"
  else
    d_warn "tor not installed ('$PROG up' installs it)"
  fi
  if command -v curl >/dev/null 2>&1; then d_ok "curl $(curl --version | head -1 | awk '{print $2}')"
  else d_warn "curl not installed ('$PROG up' installs it)"; fi
  if command -v python3 >/dev/null 2>&1; then
    if python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' 2>/dev/null; then d_ok "python3 $(python3 --version 2>&1 | awk '{print $2}')"
    else d_warn "python3 $(python3 --version 2>&1 | awk '{print $2}') is too old, the gateway needs 3.8+"; fi
  else
    d_warn "python3 not installed ('$PROG gateway on' installs it)"
  fi
  if [ -r "$GEOIP" ]; then d_ok "geoip database present (country filter available)"
  else d_warn "no geoip database at ${GEOIP}: country filter needs 'sudo apt install tor-geoipdb'"; fi

  for svc in tor.service tor@default.service; do
    if systemctl is-enabled --quiet "$svc" 2>/dev/null || systemctl is-active --quiet "$svc" 2>/dev/null; then busy+=( "$svc" ); fi
  done
  if [ "${#busy[@]}" -gt 0 ]; then d_warn "${busy[*]} enabled or running: it competes for port ${START_PORT} ('$PROG up' turns it off)"
  else d_ok "default tor service is off"; fi

  if command -v ss >/dev/null 2>&1; then
    for p in "$START_PORT" "$(ctrl_port "$START_PORT")" "$GW_PORT"; do
      if port_listening "$p" && ! port_owned "$p"; then d_warn "port ${p} is already used by something else"; bad=1; fi
    done
    if [ "$bad" = 0 ]; then d_ok "ports ${START_PORT}, $(ctrl_port "$START_PORT") and ${GW_PORT} are free or ours"; fi
  else
    d_warn "ss not found, skipped port checks (apt install iproute2)"
  fi

  kb=$(awk '/^MemAvailable:/ { print $2 }' "$MEMINFO" 2>/dev/null || true)
  if [ -n "$kb" ]; then
    cap=$(( kb / 1024 / MB_PER_INSTANCE ))
    gb=$(awk -v k="$kb" 'BEGIN { printf "%.1f", k / 1048576 }')
    n=$(existing | wc -l)
    if [ "$cap" -lt 5 ]; then d_warn "RAM: only ${gb} GB available, room for about ${cap} more instance(s)"
    else d_ok "RAM: ${gb} GB available, room for about ${cap} more instance(s) at ~${MB_PER_INSTANCE} MB each (pool has ${n})"; fi
  fi
  return 0
}

doctor_pool() {
  local ports=() st=() i n run=0 ready=0 boot=0 down=0 c cnt
  d_head "Pool"
  mapfile -t ports < <(existing)
  n=${#ports[@]}
  if [ "$n" -eq 0 ]; then info "no pool yet: sudo $PROG up 10"; return 0; fi
  if [ "$(id -u)" -eq 0 ]; then
    collect_status
    for i in "${!S_PORTS[@]}"; do
      if [ "${S_STATE[$i]:-}" != active ]; then down=$(( down + 1 ))
      elif [ "${S_PCT[$i]}" -ge 100 ]; then ready=$(( ready + 1 ))
      else boot=$(( boot + 1 )); fi
    done
    if [ "$ready" -eq "$n" ]; then d_ok "${ready}/${n} instances ready"; else d_warn "${ready}/${n} ready, ${boot} bootstrapping, ${down} not running (see '$PROG status -v')"; fi
  else
    mapfile -t st < <(systemctl is-active "${ports[@]/#/tor@}" 2>/dev/null || true)
    for i in "${!st[@]}"; do if [ "${st[$i]}" = active ]; then run=$(( run + 1 )); fi; done
    if [ "$run" -eq "$n" ]; then d_ok "${run}/${n} instances running (use sudo to see bootstrap progress)"
    else d_warn "${run}/${n} instances running (see '$PROG status -v')"; fi
  fi
  c=$(get_country)
  if [ -n "$c" ]; then
    cnt=$(country_exits "$c")
    if [ "$cnt" -lt 0 ]; then info "exit filter ${c^^} (use sudo to count matching exits)"
    elif [ "$cnt" -eq 0 ]; then d_warn "exit filter ${c^^} matches no exits right now, circuits will fail ('$PROG country off')"
    elif [ "$cnt" -lt "$n" ]; then d_warn "exit filter ${c^^}: only ${cnt} exit(s) for ${n} instances, expect repeated IPs"
    else d_ok "exit filter ${c^^}: ~${cnt} exits"; fi
  else
    info "no exit country filter"
  fi
  return 0
}

doctor_gateway() {
  local port st n run p units=()
  d_head "Gateway"
  if lb_enabled; then d_warn "'lb' is on. It is legacy (removed in 2.0) and does not rotate: use the gateway"; fi
  if ! gateway_enabled; then info "off: sudo $PROG gateway on"; return 0; fi
  port=$(gw_get port)
  st=$(systemctl is-active torlanes-gateway.service 2>/dev/null || true)
  if [ "$st" != active ]; then d_warn "service is ${st:-unknown}: journalctl -u torlanes-gateway"
  elif port_listening "$port"; then d_ok "listening on $(gw_get bind):${port}"
  else d_warn "service is active but nothing listens on port ${port}"; fi
  if spread_on; then
    info "spread mode on ($(usable_counts))"
  else
    n=$(grep -c . "$GW_PORTS" 2>/dev/null || true)
    mapfile -t units < <(for p in $(existing); do echo "tor@${p}"; done)
    run=$(systemctl is-active "${units[@]}" 2>/dev/null | grep -c '^active$' || true)
    if [ "${n:-0}" -eq "${run:-0}" ]; then d_ok "rotating over ${n:-0} instance(s)"
    else d_warn "rotating over ${n:-0} instance(s) but ${run:-0} are running: sudo $PROG gateway sync"; fi
  fi
  return 0
}

# One real request per layer
doctor_live() {
  local list=() p ip bind a b
  d_head "Live check"
  mapfile -t list < <(existing)
  if [ "${#list[@]}" -eq 0 ]; then info "skipped: no pool"; return 0; fi
  p=${list[0]}
  ip=$(probe_ip "127.0.0.1:${p}")
  if [ "$ip" = ERR ]; then d_warn "no answer through port ${p} (still bootstrapping? '$PROG status')"
  else d_ok "port ${p} exits via ${ip} ($(echo "$ip" | geo_lookup | awk '{ print toupper($2) }'))"; fi
  if gateway_enabled; then
    bind=$(gw_get bind); if [ "$bind" = 0.0.0.0 ]; then bind=127.0.0.1; fi
    a=$(probe_ip "${bind}:$(gw_get port)")
    b=$(probe_ip "${bind}:$(gw_get port)")
    if [ "$a" = ERR ] && [ "$b" = ERR ]; then d_warn "no answer through the gateway"
    elif [ "$a" = "$b" ]; then d_ok "gateway answered, same IP twice (${a}), which can happen"
    else d_ok "gateway answered with two different IPs (${a}, ${b})"; fi
  fi
  return 0
}

cmd_doctor() {
  local live=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --live) live=1 ;;
      *) die "usage: $PROG doctor [--live]" ;;
    esac
    shift
  done
  D_WARN=0
  banner "doctor (read-only, changes nothing)"
  doctor_host
  doctor_pool
  doctor_gateway
  if [ "$live" = 1 ]; then doctor_live; fi
  printf '\n'
  if [ "$D_WARN" -eq 0 ]; then ok "all checks passed"
  else info "${D_WARN} warning(s) above, nothing was changed"; fi
  return 0
}
