#!/usr/bin/env bash
# torlanes - a scalable pool of isolated Tor SOCKS proxies for parallel workloads (Debian/Ubuntu tor@<port> units)
#
#   sudo ./torlanes.sh up <N>            create/start N instances, removing extras (alias: scale)
#   sudo ./torlanes.sh down              stop and remove ALL pool instances
#   sudo ./torlanes.sh status [-v]       health heatmap (-v: per-instance table)
#   sudo ./torlanes.sh rotate [port|all] new circuit (NEWNYM) for one or all instances
#   sudo ./torlanes.sh test              check exit IPs
#
# Env: START_PORT=9050 CTRL_BASE=9150 BATCH=10 BATCH_SLEEP=5 BOOT_TIMEOUT=300 TEST_PAR=10 NO_COLOR=1
set -euo pipefail

START_PORT=${START_PORT:-9050}
CTRL_BASE=${CTRL_BASE:-9150}        # control port = CTRL_BASE + (socks_port - START_PORT)
BATCH=${BATCH:-10}                  # instances launched per batch
BATCH_SLEEP=${BATCH_SLEEP:-5}       # pause between batches (seconds)
BOOT_TIMEOUT=${BOOT_TIMEOUT:-300}   # max wait for bootstrap (seconds)
TEST_PAR=${TEST_PAR:-10}            # parallel probes during `test`
INST_BASE=/etc/tor/instances
VERSION=1.0

# ------------------------------------------------------------------ UI layer
IS_TTY=0; [ -t 1 ] && IS_TTY=1
if [ "$IS_TTY" = 1 ] && [ -z "${NO_COLOR:-}" ]; then
  E=$'\033'
  G="${E}[32m"; BG="${E}[1;32m"; R="${E}[31m"; Y="${E}[33m"
  C="${E}[36m"; B="${E}[1m"; D="${E}[2m"; X="${E}[0m"
else
  G=; BG=; R=; Y=; C=; B=; D=; X=
fi

case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
  *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*)
    FULL="█"; EMPTY="░"; DOT="■"; TICK="✔"; CROSS="✘"; WARN="▲"; ARROW="›"
    SPIN=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏) ;;
  *)
    FULL="#"; EMPTY="-"; DOT="#"; TICK="+"; CROSS="x"; WARN="!"; ARROW=">"
    SPIN=('|' '/' '-' '\') ;;
esac

if [ "$IS_TTY" = 1 ]; then
  printf '%s' "${E}[?25l"                       # hide cursor
  trap 'printf "%s" "${E}[?25h"' EXIT           # always restore it
  trap 'printf "\n"; exit 130' INT TERM
fi

ok()    { printf '  %s%s%s %s\n' "$BG" "$TICK" "$X" "$*"; }
info()  { printf '  %s%s%s %s\n' "$C" "$ARROW" "$X" "$*"; }
warn()  { printf '  %s%s%s %s\n' "$Y" "$WARN" "$X" "$*" >&2; }
err()   { printf '  %s%s%s %s\n' "$R" "$CROSS" "$X" "$*" >&2; }
die()   { err "$*"; exit 1; }
dim()   { printf '%s%s%s' "$D" "$*" "$X"; }

banner() {
  printf '\n  %s●%s %storlanes%s %s v%s%s\n' "$BG" "$X" "$B" "$X" "$D" "$VERSION" "$X"
  [ -n "${1:-}" ] && printf '  %s%s%s\n' "$D" "$1" "$X"
  printf '\n'
}

# bar <done> <total> [width]  -> prints a coloured bar (no newline)
bar() {
  local d=$1 t=$2 w=${3:-28} i filled on="" off=""
  [ "$t" -gt 0 ] || t=1
  filled=$(( d * w / t ))
  for ((i = 0; i < w; i++)); do
    if [ "$i" -lt "$filled" ]; then on+="$FULL"; else off+="$EMPTY"; fi
  done
  printf '%s%s%s%s%s%s' "$G" "$on" "$X" "$D" "$off" "$X"
}

SPIN_I=0; LAST_STEP=-1
# progress <label> <done> <total> [suffix]   (redraws in place on a TTY)
progress() {
  local label=$1 d=$2 t=$3 suffix=${4:-} pct
  pct=$(( t > 0 ? d * 100 / t : 0 ))
  if [ "$IS_TTY" = 1 ]; then
    SPIN_I=$(( (SPIN_I + 1) % ${#SPIN[@]} ))
    printf '\r\033[K  %s%s%s %-10s %s %s%3d%%%s  %s%s%s' \
      "$C" "${SPIN[$SPIN_I]}" "$X" "$label" "$(bar "$d" "$t")" "$BG" "$pct" "$X" "$D" "$suffix" "$X"
  else
    local step=$(( pct / 25 ))
    if [ "$step" != "$LAST_STEP" ]; then
      printf '  %s: %s%% %s\n' "$label" "$pct" "$suffix"; LAST_STEP=$step
    fi
  fi
}
# progress_end <message>  -> replaces the bar with a green tick line
progress_end() {
  [ "$IS_TTY" = 1 ] && printf '\r\033[K'
  LAST_STEP=-1
  ok "$*"
}

# --------------------------------------------------------------- core helpers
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
}

write_torrc() {
  local p=$1
  cat > "${INST_BASE}/${p}/torrc" <<EOF
SocksPort 127.0.0.1:${p} IsolateSOCKSAuth
ControlPort 127.0.0.1:$(ctrl_port "$p")
CookieAuthentication 1
CookieAuthFileGroupReadable 1
NumEntryGuards 3
EOF
}

create_instance() {
  local p=$1
  [ -d "${INST_BASE}/${p}" ] || tor-instance-create "$p" >/dev/null
  write_torrc "$p"
}

destroy_instance() {
  local p=$1
  systemctl disable --now "tor@${p}.service" >/dev/null 2>&1 || true
  rm -rf "${INST_BASE}/${p}" "/var/lib/tor-instances/${p}" "/run/tor-instances/${p}"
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
      warn "${ready}/${n} bootstrapped after ${BOOT_TIMEOUT}s - run '$0 status'"; return 0
    fi
    sleep 2
  done
}

# ------------------------------------------------------------------- commands
cmd_up() {
  need_root
  local n=${1:-}
  [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] || die "usage: $0 up <N>"
  [ "$n" -le $(( CTRL_BASE - START_PORT )) ] \
    || die "N=$n would overlap SOCKS and control ports; raise CTRL_BASE (e.g. CTRL_BASE=9500 sudo -E $0 up $n)"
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
}

cmd_status() {
  local verbose=0; [ "${1:-}" = "-v" ] && verbose=1
  local list=() p st pct ready=0 boot=0 down=0 col=0 line="" total
  mapfile -t list < <(existing)
  total=${#list[@]}
  banner "pool status"
  [ "$total" -gt 0 ] || { info "no instances. Try: sudo $0 up 10"; return 0; }

  [ "$verbose" = 1 ] && printf '  %s%-7s %-10s %s%s\n' "$D" PORT STATE BOOTSTRAP "$X"
  for p in "${list[@]}"; do
    st=$(systemctl is-active "tor@${p}.service" 2>/dev/null || true)
    pct=$(bootstrap_pct "$p")
    local colr
    if [ "$st" != active ]; then colr=$R; down=$(( down + 1 ))
    elif [ "$pct" -ge 100 ]; then colr=$G; ready=$(( ready + 1 ))
    else colr=$Y; boot=$(( boot + 1 )); fi

    if [ "$verbose" = 1 ]; then
      printf '  %s%s%s %-5s %-10s %s %s%%\n' "$colr" "$DOT" "$X" "$p" "$st" "$(bar "$pct" 100 16)" "$pct"
    else
      [ "$col" -eq 0 ] && line="  ${D}$(printf '%-5s' "$p")${X}  "
      line+="${colr}${DOT}${X} "
      col=$(( col + 1 ))
      if [ "$col" -eq 10 ]; then printf '%s\n' "$line"; col=0; line=""; fi
    fi
  done
  [ "$col" -gt 0 ] && printf '%s\n' "$line"

  printf '\n  %s%s%s ready %s  %s%s%s bootstrapping %s  %s%s%s down %s\n' \
    "$G" "$DOT" "$X" "$ready" "$Y" "$DOT" "$X" "$boot" "$R" "$DOT" "$X" "$down"
  printf '  %s\n\n' "$(bar "$ready" "$total" 40) ${ready}/${total}"
}

rotate_one() {
  local p=$1 cookie hex resp n
  cookie="/run/tor-instances/${p}/control.authcookie"
  [ -r "$cookie" ] || return 1
  hex=$(od -An -tx1 -v "$cookie" | tr -d ' \n')
  exec 3<>"/dev/tcp/127.0.0.1/$(ctrl_port "$p")" 2>/dev/null || return 1
  printf 'AUTHENTICATE %s\r\nSIGNAL NEWNYM\r\nQUIT\r\n' "$hex" >&3
  resp=$(timeout 3 cat <&3 || true)
  exec 3<&- 3>&-
  n=$(grep -c '^250 OK' <<<"$resp" || true)
  [ "$n" -ge 2 ]
}

cmd_rotate() {
  need_root
  local target=${1:-all} list=() p i=0 good=0 bad=()
  banner "requesting fresh circuits"
  if [ "$target" = all ]; then mapfile -t list < <(existing); else list=( "$target" ); fi
  [ "${#list[@]}" -gt 0 ] || die "no instances"
  for p in "${list[@]}"; do
    progress "Rotating" "$i" "${#list[@]}" "port $p"
    if rotate_one "$p"; then good=$(( good + 1 )); else bad+=( "$p" ); fi
    i=$(( i + 1 ))
  done
  progress_end "${good}/${#list[@]} instances accepted NEWNYM"
  [ "${#bad[@]}" -gt 0 ] && warn "failed: ${bad[*]}  (Tor rate-limits NEWNYM to ~1 per 10s)"
  return 0
}

cmd_test() {
  local list=() p out total done_n ok_n distinct
  mapfile -t list < <(existing)
  total=${#list[@]}
  banner "probing exit IPs through ${total} instances"
  [ "$total" -gt 0 ] || die "no instances"
  out=$(mktemp)
  for p in "${list[@]}"; do
    while [ "$(jobs -rp | wc -l)" -ge "$TEST_PAR" ]; do
      wait -n || true
      progress "Probing" "$(wc -l < "$out")" "$total"
    done
    ( ip=$(curl -s --max-time 30 --socks5-hostname "127.0.0.1:${p}" https://api.ipify.org || true)
      [[ "$ip" =~ ^[0-9a-fA-F.:]+$ ]] || ip=ERR
      echo "${p} ${ip}" >> "$out" ) &
  done
  while [ "$(jobs -rp | wc -l)" -gt 0 ]; do
    wait -n || true
    progress "Probing" "$(wc -l < "$out")" "$total"
  done
  done_n=$(wc -l < "$out")
  progress_end "Probed ${done_n}/${total}"

  ok_n=$(awk '$2!="ERR"' "$out" | wc -l)
  distinct=$(awk '$2!="ERR"{print $2}' "$out" | sort -u | wc -l)
  printf '\n  %-16s %s %s/%s\n' "Responding" "$(bar "$ok_n" "$total" 30)" "$ok_n" "$total"
  printf '  %-16s %s %s/%s\n\n' "Distinct exits" "$(bar "$distinct" "$total" 30)" "$distinct" "$total"

  local dups; dups=$(awk '$2!="ERR"{print $2}' "$out" | sort | uniq -c | sort -rn | awk '$1>1' | head -5)
  if [ -n "$dups" ]; then
    printf '  %sShared exits (normal at scale):%s\n' "$D" "$X"
    while read -r cnt ip; do printf '    %s  x%s\n' "$ip" "$cnt"; done <<<"$dups"
    printf '\n'
  fi
  local failed; failed=$(awk '$2=="ERR"{print $1}' "$out" | sort -n | tr '\n' ' ')
  [ -n "$failed" ] && warn "no response from ports: ${failed}(still bootstrapping? see '$0 status')"
  rm -f "$out"
  return 0
}

usage() {
  banner "scalable isolated Tor SOCKS proxies for parallel workloads"
  cat <<EOF
  ${B}sudo $0 up <N>${X}             create/start N instances (scales up or down)
  ${B}sudo $0 down${X}               remove every instance
  ${B}sudo $0 status [-v]${X}        health heatmap (-v for a table)
  ${B}sudo $0 rotate [port|all]${X}  request new circuits
  ${B}sudo $0 test${X}               check exit IPs

  ${D}Worker i uses SOCKS port ${START_PORT}+i. Env: START_PORT CTRL_BASE BATCH BATCH_SLEEP BOOT_TIMEOUT NO_COLOR${X}

EOF
}

main() {
  case "${1:-}" in
    up|scale) shift; cmd_up "${1:-}" ;;
    down)     cmd_down ;;
    status)   shift; cmd_status "${1:-}" ;;
    rotate)   shift; cmd_rotate "${1:-all}" ;;
    test)     cmd_test ;;
    *)        usage; exit 1 ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi