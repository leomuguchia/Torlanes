# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# status.sh - status: heatmap, table, --watch and --short
# Sourced by bin/torlanes; not meant to be run directly.

declare -A BOOT_CACHE=()   # port -> bootstrap % (cached once it reaches 100)
S_PORTS=(); S_STATE=(); S_PCT=()

# Gather state for every instance (one systemctl call for all units)
collect_status() {
  S_PORTS=(); S_STATE=(); S_PCT=()
  mapfile -t S_PORTS < <(existing)
  [ "${#S_PORTS[@]}" -gt 0 ] || return 0
  local units=() p i v
  for p in "${S_PORTS[@]}"; do units+=( "tor@${p}.service" ); done
  mapfile -t S_STATE < <(systemctl is-active "${units[@]}" 2>/dev/null || true)
  for i in "${!S_PORTS[@]}"; do
    p=${S_PORTS[$i]}
    if [ "${S_STATE[$i]:-}" != active ]; then
      unset 'BOOT_CACHE[$p]'; v=0
    elif [ "${BOOT_CACHE[$p]:-0}" = 100 ]; then
      v=100
    else
      v=$(bootstrap_pct "$p"); BOOT_CACHE[$p]=$v
    fi
    S_PCT+=( "$v" )
  done
}

# Draw the heatmap (or table) from the collected state
render_status() {
  local verbose=$1 i p colr ready=0 boot=0 down=0 col=0 line="" total=${#S_PORTS[@]}
  if [ "$total" -eq 0 ]; then info "no instances. Try: sudo $PROG up 10"; return 0; fi
  if [ "$verbose" = 1 ]; then printf '  %s%-7s %-10s %s%s\n' "$D" PORT STATE BOOTSTRAP "$X"; fi
  for i in "${!S_PORTS[@]}"; do
    p=${S_PORTS[$i]}
    if [ "${S_STATE[$i]:-}" != active ]; then colr=$R; down=$(( down + 1 ))
    elif [ "${S_PCT[$i]}" -ge 100 ]; then colr=$G; ready=$(( ready + 1 ))
    else colr=$Y; boot=$(( boot + 1 )); fi

    if [ "$verbose" = 1 ]; then
      printf '  %s%s%s %-5s %-10s %s %s%%\n' "$colr" "$DOT" "$X" "$p" "${S_STATE[$i]:-?}" "$(bar "${S_PCT[$i]}" 100 16)" "${S_PCT[$i]}"
    else
      if [ "$col" -eq 0 ]; then line="  ${D}$(printf '%-5s' "$p")${X}  "; fi
      line+="${colr}${DOT}${X} "
      col=$(( col + 1 ))
      if [ "$col" -eq 10 ]; then printf '%s\n' "$line"; col=0; line=""; fi
    fi
  done
  if [ "$col" -gt 0 ]; then printf '%s\n' "$line"; fi

  printf '\n  %s%s%s ready %s  %s%s%s bootstrapping %s  %s%s%s down %s\n' \
    "$G" "$DOT" "$X" "$ready" "$Y" "$DOT" "$X" "$boot" "$R" "$DOT" "$X" "$down"
  printf '  %s %s/%s\n\n' "$(bar "$ready" "$total" 40)" "$ready" "$total"
}

# Live dashboard: redraws in place on the alternate screen until you press q
watch_status() {
  local verbose=$1 interval=$2 frame line key
  [ -t 0 ] && [ "$IS_TTY" = 1 ] || die "--watch needs an interactive terminal"
  printf '%s' "${E}[?1049h${E}[?25l"
  trap 'printf "%s" "${E}[?1049l${E}[?25h"' EXIT
  while :; do
    collect_status
    frame=$(
      printf '\n  %s●%s %storlanes%s  %slive · every %ss · q to quit%s\n\n' "$BG" "$X" "$B" "$X" "$D" "$interval" "$X"
      render_status "$verbose"
    )
    printf '%s' "${E}[H"
    while IFS= read -r line; do printf '%s%s\n' "$line" "${E}[K"; done <<<"$frame"
    printf '%s' "${E}[J"
    key=""
    read -rsn1 -t "$interval" key || true
    if [ "$key" = q ] || [ "$key" = Q ]; then break; fi
  done
}

cmd_status() {
  local verbose=0 watch=0 short=0 interval=2 a
  for a in "$@"; do
    case "$a" in
      -v|--verbose)  verbose=1 ;;
      -w|--watch)    watch=1 ;;
      -s|--short)    short=1 ;;
      --interval=*)  interval=${a#*=} ;;
      *) die "unknown option: $a" ;;
    esac
  done
  [[ "$interval" =~ ^[0-9]+$ ]] && [ "$interval" -ge 1 ] || die "bad --interval (whole seconds >= 1)"

  if [ "$short" = 1 ]; then          # scripting mode: "60/60 ready", exit 1 if not all ready
    collect_status
    local i ready=0
    for i in "${!S_PORTS[@]}"; do
      if [ "${S_STATE[$i]:-}" = active ] && [ "${S_PCT[$i]}" -ge 100 ]; then ready=$(( ready + 1 )); fi
    done
    echo "${ready}/${#S_PORTS[@]} ready"
    [ "$ready" -eq "${#S_PORTS[@]}" ] && [ "$ready" -gt 0 ]
    return
  fi
  if [ "$watch" = 1 ]; then watch_status "$verbose" "$interval"; return 0; fi

  banner "pool status"
  collect_status
  render_status "$verbose"
}
