# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# rotate.sh - fresh circuits via the control port (NEWNYM)
# Sourced by bin/torlanes; not meant to be run directly.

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
