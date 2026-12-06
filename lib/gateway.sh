# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# gateway.sh - rotating SOCKS endpoint: fresh circuit per connection, sticky with a username
# Sourced by bin/torlanes; not meant to be run directly.

GW_PORT=${GW_PORT:-9000}
GW_BIND=${GW_BIND:-127.0.0.1}
GW_PORTS="${STATE_DIR}/gateway.ports"
GW_SCRIPT="${STATE_DIR}/gateway.py"
GW_CONF="${STATE_DIR}/gateway.conf"
GW_UNIT=/etc/systemd/system/torlanes-gateway.service

gateway_enabled() { [ -f "$GW_UNIT" ]; }

# gw_wait_port <port> [tries]: true once something listens (default 20 x 0.25s)
gw_wait_port() {
  local port=$1 tries=${2:-20} i
  for (( i = 0; i < tries; i++ )); do
    if [ -n "$(ss -H -tln "sport = :${port}" 2>/dev/null)" ]; then return 0; fi
    sleep 0.25
  done
  return 1
}
gw_get() { sed -n "s/^$1=//p" "$GW_CONF" 2>/dev/null | head -1 || true; }

ensure_python() {
  command -v python3 >/dev/null 2>&1 && return 0
  info "installing python3"
  apt-get update -qq >/dev/null && apt-get install -y -qq python3 >/dev/null
}

# Ready instances, one port per line (only bucketed ones in spread mode). Prints how many.
write_gw_ports() {
  local i p n=0 tmp
  collect_status
  tmp=$(mktemp)
  for i in "${!S_PORTS[@]}"; do
    p=${S_PORTS[$i]}
    if spread_on && [ -z "$(bucket_get "$p")" ]; then continue; fi
    if [ "${S_STATE[$i]:-}" = active ] && [ "${S_PCT[$i]}" -ge 100 ]; then
      if spread_on; then echo "$p $(group_get "$p")" >> "$tmp"; else echo "$p" >> "$tmp"; fi
      n=$(( n + 1 ))
    fi
  done
  mkdir -p "$STATE_DIR"
  install -m 644 "$tmp" "$GW_PORTS"
  rm -f "$tmp"
  echo "$n"
}

# Copy the script where the unprivileged service can read it; true when it changed
gw_install_script() {
  mkdir -p "$STATE_DIR"
  if cmp -s "${TORLANES_LIB}/gateway.py" "$GW_SCRIPT" 2>/dev/null; then return 1; fi
  install -m 644 "${TORLANES_LIB}/gateway.py" "$GW_SCRIPT"
}

gateway_sync() {
  gateway_enabled || die "gateway is off (run: sudo $PROG gateway on)"
  local n
  if spread_on; then spread_refresh; fi
  n=$(write_gw_ports)
  if gw_install_script; then systemctl restart torlanes-gateway.service; fi
  ok "Gateway synced: ${n} instance(s) in rotation"
}

# Extra gateway.py flags for spread mode, nothing when off
gw_extra_args() {
  spread_on || return 0
  printf ' --exclusive --wait %s --max-waiting %s --idle-timeout %s' \
    "$(spread_get wait)" "$(spread_get max_waiting)" "$(spread_get idle)"
}

# gw_write_unit <port> <bind>
gw_write_unit() {
  local port=$1 bind=$2 extra
  extra=$(gw_extra_args)
  cat > "$GW_UNIT" <<EOT
[Unit]
Description=torlanes rotating SOCKS gateway
After=network.target

[Service]
ExecStart=$(command -v python3) ${GW_SCRIPT} --bind ${bind} --port ${port} --ports-file ${GW_PORTS}${extra}
User=nobody
Restart=on-failure
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOT
}

gateway_on() {
  need_root
  local port=${1:-$GW_PORT}
  [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 1024 ] && [ "$port" -le 65535 ] || die "bad port: $port"
  banner "rotating gateway"
  if [ "$GW_BIND" != 127.0.0.1 ]; then
    warn "binding to ${GW_BIND}: anyone who can reach it can use your pool. Firewall it!"
  fi
  if lb_enabled && [ "$(lb_get port)" = "$port" ]; then
    die "'lb' is using port ${port}: run '$PROG lb off' or pick another (sudo $PROG gateway on 9001)"
  fi
  if ! gateway_enabled && [ -n "$(ss -H -tln "sport = :${port}" 2>/dev/null)" ]; then
    die "port ${port} is already in use"
  fi
  ensure_python
  if [ -z "$(existing)" ]; then warn "no instances yet - run '$PROG up N' first (gateway starts empty)"; fi
  gw_install_script || true
  write_gw_ports >/dev/null
  printf 'port=%s\nbind=%s\n' "$port" "$GW_BIND" > "$GW_CONF"
  if spread_on; then spread_refresh; write_gw_ports >/dev/null; fi
  gw_write_unit "$port" "$GW_BIND"
  systemctl daemon-reload
  systemctl enable torlanes-gateway.service >/dev/null 2>&1
  systemctl restart torlanes-gateway.service
  if ! gw_wait_port "$port"; then
    warn "gateway may still be starting: check '$PROG gateway status' or 'journalctl -u torlanes-gateway'"
    return 0
  fi
  ok "Gateway live on ${GW_BIND}:${port}"
  printf '\n  %sNo username: a fresh circuit on every connection%s\n      %ssocks5h://%s:%s%s\n' "$B" "$X" "$C" "$GW_BIND" "$port" "$X"
  printf '\n  %sWith a username: a sticky session (same username, same IP)%s\n      %ssocks5h://my-session:x@%s:%s%s\n\n' "$B" "$X" "$C" "$GW_BIND" "$port" "$X"
}

gateway_off() {
  need_root
  banner "rotating gateway"
  gateway_enabled || { info "already off"; return 0; }
  systemctl disable --now torlanes-gateway.service >/dev/null 2>&1 || true
  if spread_on; then spread_clear; fi
  rm -f "$GW_UNIT" "$GW_PORTS" "$GW_SCRIPT" "$GW_CONF"
  systemctl daemon-reload
  ok "Gateway removed (the proxy pool itself is untouched)"
}

gateway_status() {
  banner "rotating gateway"
  gateway_enabled || { info "off. Enable it with: sudo $PROG gateway on"; return 0; }
  local st n
  st=$(systemctl is-active torlanes-gateway.service 2>/dev/null || true)
  n=$(grep -c . "$GW_PORTS" 2>/dev/null || true)
  printf '  %-10s %s\n' "State" "$st"
  printf '  %-10s %s:%s\n' "Endpoint" "$(gw_get bind)" "$(gw_get port)"
  printf '  %-10s %s instance(s) in rotation\n' "Pool" "${n:-0}"
  printf '  %-10s %s\n\n' "Spread" "$(if spread_on; then echo "on ($(usable_counts))"; else echo off; fi)"
}

cmd_gateway() {
  case "${1:-}" in
    on)     shift; gateway_on "${1:-}" ;;
    off)    gateway_off ;;
    sync)   need_root; gateway_sync ;;
    status) gateway_status ;;
    test)   shift; test_gateway "${1:-10}" ;;
    spread) shift; cmd_spread "$@" ;;
    *) banner "rotating gateway"
       printf '  %ssudo %s gateway on [port]%s   one SOCKS address that rotates IPs (default %s)\n' "$B" "$PROG" "$X" "$GW_PORT"
       printf '  %ssudo %s gateway off%s         remove it\n' "$B" "$PROG" "$X"
       printf '  %ssudo %s gateway sync%s        refresh from the current pool\n' "$B" "$PROG" "$X"
       printf '  %s%s gateway status%s       show state and pool size\n' "$B" "$PROG" "$X"
       printf '  %s%s gateway test [N]%s     N requests: rotating vs sticky\n' "$B" "$PROG" "$X"
       printf '  %ssudo %s gateway spread on|off|status|usable%s   keep concurrent requests apart\n\n' "$B" "$PROG" "$X"
       exit 1 ;;
  esac
}
