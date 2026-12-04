# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# probe.sh - exit-IP test across the pool
# Sourced by bin/torlanes; not meant to be run directly.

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
  [ -n "$failed" ] && warn "no response from ports: ${failed}(still bootstrapping? see '$PROG status')"
  rm -f "$out"
  return 0
}
