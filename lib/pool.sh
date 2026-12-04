# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# pool.sh - scaling the pool: up / down
# Sourced by bin/torlanes; not meant to be run directly.

cmd_up() {
  need_root
  local n=${1:-}
  [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] || die "usage: $PROG up <N>"
  [ "$n" -le $(( CTRL_BASE - START_PORT )) ] \
    || die "N=$n would overlap SOCKS and control ports; raise CTRL_BASE (e.g. CTRL_BASE=9500 sudo -E $PROG up $n)"
  ensure_tor
  banner "scaling pool to ${n} instances  ·  SOCKS ${START_PORT}-$(( START_PORT + n - 1 ))"

  systemctl disable --now tor@default.service >/dev/null 2>&1 || true
  systemctl disable --now tor.service >/dev/null 2>&1 || true

  local want=() extras=() p i=0 total
  for i in $(seq 0 $(( n - 1 ))); do want+=( $(( START_PORT + i )) ); done

  # 1. scale down
  for p in $(existing); do
    if [ "$p" -lt "$START_PORT" ] || [ "$p" -ge $(( START_PORT + n )) ]; then extras+=( "$p" ); fi
  done
  if [ "${#extras[@]}" -gt 0 ]; then
    i=0; total=${#extras[@]}
    for p in "${extras[@]}"; do
      progress "Removing" "$i" "$total" "port $p"; destroy_instance "$p"; i=$(( i + 1 ))
    done
    progress_end "Removed ${total} surplus instance(s)"
  fi

  # 2. create + launch in batches
  i=0
  for p in "${want[@]}"; do
    progress "Launching" "$i" "$n" "port $p"
    create_instance "$p"
    systemctl enable "tor@${p}.service" >/dev/null 2>&1
    systemctl is-active --quiet "tor@${p}.service" || systemctl start "tor@${p}.service" --no-block
    i=$(( i + 1 ))
    if [ $(( i % BATCH )) -eq 0 ] && [ "$i" -lt "$n" ]; then
      progress "Launching" "$i" "$n" "cooling down ${BATCH_SLEEP}s"
      sleep "$BATCH_SLEEP"
    fi
  done
  progress_end "Launched ${n} instance(s)"

  # 3. wait for circuits
  wait_bootstrap "$n" "${want[@]}"
  if lb_enabled; then lb_sync; fi

  printf '\n  %sReady.%s  Point worker %si%s at:\n\n' "$BG" "$X" "$B" "$X"
  printf '      %ssocks5h://127.0.0.1:$((%s + i))%s\n' "$C" "$START_PORT" "$X"
  printf '      %s%s ... %s%s\n\n' "$D" "${want[0]}" "${want[-1]}" "$X"
}

cmd_down() {
  need_root
  banner "tearing down the pool"
  local list=() p i=0 total
  mapfile -t list < <(existing)
  total=${#list[@]}
  [ "$total" -gt 0 ] || { info "nothing to remove"; return 0; }
  for p in "${list[@]}"; do
    progress "Removing" "$i" "$total" "port $p"; destroy_instance "$p"; i=$(( i + 1 ))
  done
  systemctl daemon-reload
  progress_end "Removed ${total} instance(s)"
  if lb_enabled; then lb_sync; fi
}
