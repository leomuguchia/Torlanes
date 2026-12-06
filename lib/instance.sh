# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# instance.sh - create/destroy a single Tor instance and wait for bootstrap
# Sourced by bin/torlanes; not meant to be run directly.

RELOADED=()   # running instances whose torrc changed and were reloaded

need_root() { [ "$(id -u)" -eq 0 ] || die "run with sudo"; }
ctrl_port() { echo $(( CTRL_BASE + $1 - START_PORT )); }

existing() {
  [ -d "$INST_BASE" ] || return 0
  find "$INST_BASE" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | grep -E '^[0-9]+$' | sort -n || true
}

ensure_tor() {
  if ! command -v tor >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
    info "installing tor + curl"
    apt-get update -qq >/dev/null && apt-get install -y -qq tor curl >/dev/null
  fi
  command -v tor-instance-create >/dev/null 2>&1 \
    || die "tor-instance-create missing (install the Debian/Ubuntu 'tor' package)"
  if [ ! -r "$GEOIP" ]; then
    info "installing tor-geoipdb"
    apt-get install -y -qq tor-geoipdb >/dev/null 2>&1 || true
  fi
}

# Returns 0 when the file changed, 1 when it was already up to date
write_torrc() {
  local p=$1 f new
  f="${INST_BASE}/${p}/torrc"
  new=$(cat <<EOT
SocksPort 127.0.0.1:${p} IsolateSOCKSAuth
ControlPort 127.0.0.1:$(ctrl_port "$p")
CookieAuthentication 1
CookieAuthFileGroupReadable 1
NumEntryGuards 3
$(exit_nodes_torrc "$p")
EOT
)
  if [ -f "$f" ] && [ "$(cat "$f")" = "$new" ]; then return 1; fi
  printf '%s\n' "$new" > "$f"
}

create_instance() {
  local p=$1
  [ -d "${INST_BASE}/${p}" ] || tor-instance-create "$p" >/dev/null
  if write_torrc "$p" && systemctl is-active --quiet "tor@${p}.service"; then
    systemctl reload "tor@${p}.service" >/dev/null 2>&1 \
      || systemctl restart "tor@${p}.service" >/dev/null 2>&1 || true
    RELOADED+=( "$p" )
  fi
  return 0
}

# After a reload, drop old circuits so the new exit filter applies right away
renew_reloaded() {
  [ "${#RELOADED[@]}" -gt 0 ] || return 0
  local p
  sleep 2
  for p in "${RELOADED[@]}"; do rotate_one "$p" || true; done
  RELOADED=()
}

destroy_instance() {
  local p=$1
  systemctl disable --now "tor@${p}.service" >/dev/null 2>&1 || true
  rm -rf "${INST_BASE:?}/${p}" "${TOR_DATA:?}/${p}" "/run/tor-instances/${p}"
  userdel "_tor-${p}" >/dev/null 2>&1 || true
  if getent group "_tor-${p}" >/dev/null 2>&1; then groupdel "_tor-${p}" >/dev/null 2>&1 || true; fi
}

bootstrap_pct() {
  journalctl -u "tor@$1" --no-pager -n 100 2>/dev/null \
    | grep -o 'Bootstrapped [0-9]*%' | tail -1 | grep -o '[0-9]*' || echo 0
}

wait_bootstrap() {
  local n=$1; shift
  local -A pct=()
  local t0=$SECONDS p v sum ready
  while :; do
    sum=0; ready=0
    for p in "$@"; do
      v=${pct[$p]:-0}
      if [ "$v" -lt 100 ]; then v=$(bootstrap_pct "$p"); pct[$p]=$v; fi
      sum=$(( sum + v ))
      if [ "$v" -eq 100 ]; then ready=$(( ready + 1 )); fi
    done
    progress "Bootstrap" "$sum" $(( n * 100 )) "${ready}/${n} ready · $(( SECONDS - t0 ))s"
    if [ "$ready" -eq "$n" ]; then
      progress_end "All ${n} circuits bootstrapped in $(( SECONDS - t0 ))s"; return 0
    fi
    if [ $(( SECONDS - t0 )) -ge "$BOOT_TIMEOUT" ]; then
      [ "$IS_TTY" = 1 ] && printf '\r\033[K'
      warn "${ready}/${n} bootstrapped after ${BOOT_TIMEOUT}s - run '$PROG status'"; return 0
    fi
    sleep 2
  done
}
