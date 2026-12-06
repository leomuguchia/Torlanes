# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# probe.sh - exit-IP tests: pool probe, rotation check, unique-identity check
# Sourced by bin/torlanes; not meant to be run directly.

# probe_ip <host:port> [socks-username]  -> exit IP, or ERR
# Tor isolates circuits per SOCKS username (IsolateSOCKSAuth), so a new username means a new circuit.
probe_ip() {
  local ep=$1 user=${2:-} px ip
  px="socks5h://${ep}"
  if [ -n "$user" ]; then px="socks5h://${user}:x@${ep}"; fi
  ip=$(curl -s --max-time 30 -x "$px" https://api.ipify.org || true)
  [[ "$ip" =~ ^[0-9a-fA-F.:]+$ ]] || ip=ERR
  echo "$ip"
}

# probe_ports <outfile> <label> <port>...  -> lines "port ip", TEST_PAR at a time
probe_ports() {
  local out=$1 label=$2 p total; shift 2
  total=$#
  : > "$out"
  for p in "$@"; do
    while [ "$(jobs -rp | wc -l)" -ge "$TEST_PAR" ]; do
      wait -n || true; progress "$label" "$(wc -l < "$out")" "$total"
    done
    ( ip=$(probe_ip "127.0.0.1:${p}"); echo "${p} ${ip}" >> "$out" ) &
  done
  while [ "$(jobs -rp | wc -l)" -gt 0 ]; do
    wait -n || true; progress "$label" "$(wc -l < "$out")" "$total"
  done
}

# fire_requests <n> <host:port> <shared|unique|fixed> <outfile> <label>  -> one IP per line
# shared = no username, unique = new username each request, fixed = same username each request
fire_requests() {
  local n=$1 ep=$2 mode=$3 out=$4 label=$5 i u
  : > "$out"
  for i in $(seq 1 "$n"); do
    while [ "$(jobs -rp | wc -l)" -ge "$TEST_PAR" ]; do
      wait -n || true; progress "$label" "$(wc -l < "$out")" "$n"
    done
    u=""
    if [ "$mode" = unique ]; then u="tl$$-${RANDOM}${RANDOM}-${i}"
    elif [ "$mode" = fixed ]; then u="tl-sticky-$$"; fi
    ( probe_ip "$ep" "$u" >> "$out" ) &
  done
  while [ "$(jobs -rp | wc -l)" -gt 0 ]; do
    wait -n || true; progress "$label" "$(wc -l < "$out")" "$n"
  done
  progress_end "${label}: ${n} request(s) done"
}

# subnet_report <file>: distinct /24s as a share of distinct IPs, and the busiest /24.
# Counting only. IPv4 lines count, ERR and IPv6 are skipped. ASN grouping would need an ASN db.
subnet_report() {
  local k d name top n
  read -r k d name top n < <(awk -F. 'NF == 4 { n++; if (!($0 in u)) { u[$0] = 1; d++ } c[$1 "." $2 "." $3]++ }
    END { for (s in c) { k++; if (c[s] > top) { top = c[s]; name = s } } print k + 0, d + 0, name, top + 0, n + 0 }' "$1")
  [ "${n:-0}" -gt 0 ] || return 0
  printf '  %-16s %s %s/%s\n' "Distinct /24s" "$(bar "$k" "$d" 30)" "$k" "$d"
  printf '  %-16s %s.0/24  %d%%\n' "Busiest /24" "$name" $(( top * 100 / n ))
}

# report_ips <total> <file with one IP (or ERR) per line>
report_ips() {
  local total=$1 f=$2 ok_n distinct c inside
  ok_n=$({ grep -v '^ERR$' "$f" || true; } | wc -l)
  distinct=$({ grep -v '^ERR$' "$f" || true; } | sort -u | wc -l)
  printf '  %-16s %s %s/%s\n' "Responding" "$(bar "$ok_n" "$total" 30)" "$ok_n" "$total"
  printf '  %-16s %s %s/%s\n' "Distinct IPs" "$(bar "$distinct" "$total" 30)" "$distinct" "$total"
  c=$(get_country)
  if [ -n "$c" ]; then
    inside=$({ grep -v '^ERR$' "$f" || true; } | geo_lookup | awk -v w=",$c," 'index(w, "," $2 ",")' | wc -l)
    printf '  %-16s %s %s/%s\n' "In ${c^^}" "$(bar "$inside" "$ok_n" 30)" "$inside" "$ok_n"
  fi
  if [ "$ok_n" -gt 0 ]; then
    subnet_report "$f"
    printf '  %-16s %s\n' "Countries" "$({ grep -v '^ERR$' "$f" || true; } | geo_summary || true)"
  fi
  return 0
}

test_pool() {
  local list=() total out ips dups failed
  mapfile -t list < <(existing)
  total=${#list[@]}
  banner "probing exit IPs through ${total} instances"
  [ "$total" -gt 0 ] || die "no instances"
  out=$(mktemp); ips=$(mktemp)
  probe_ports "$out" "Probing" "${list[@]}"
  progress_end "Probed $(wc -l < "$out")/${total}"
  awk '{print $2}' "$out" > "$ips"
  printf '\n'
  report_ips "$total" "$ips"
  printf '\n'
  dups=$(awk '$2!="ERR"{print $2}' "$out" | sort | uniq -c | sort -rn | awk '$1>1' | head -5 || true)
  if [ -n "$dups" ]; then
    printf '  %sShared exits (normal at scale):%s\n' "$D" "$X"
    while read -r cnt ip; do printf '    %s  x%s\n' "$ip" "$cnt"; done <<<"$dups"
    printf '\n'
  fi
  failed=$(awk '$2=="ERR"{print $1}' "$out" | sort -n | tr '\n' ' ')
  if [ -n "$failed" ]; then warn "no response from ports: ${failed}(still bootstrapping? see '$PROG status')"; fi
  rm -f "$out" "$ips"
  return 0
}

# test rotate [port|all]: exit IP before and after NEWNYM
test_rotate() {
  need_root
  local target=${1:-all} list=() total p b a res changed same
  if [ "$target" = all ]; then mapfile -t list < <(existing)
  else [[ "$target" =~ ^[0-9]+$ ]] || die "usage: $PROG test rotate [port|all]"; list=( "$target" ); fi
  total=${#list[@]}
  [ "$total" -gt 0 ] || die "no instances"
  banner "rotation check on ${total} instance(s)"
  b=$(mktemp); a=$(mktemp)
  probe_ports "$b" "Before" "${list[@]}"
  progress_end "Recorded exit IPs before NEWNYM"
  for p in "${list[@]}"; do rotate_one "$p" || true; done
  info "NEWNYM sent, waiting ${ROTATE_WAIT}s for Tor's rate limit"
  sleep "$ROTATE_WAIT"
  probe_ports "$a" "After" "${list[@]}"
  progress_end "Recorded exit IPs after NEWNYM"
  res=$(awk 'NR == FNR { b[$1] = $2; next }
             ($1 in b) && b[$1] != "ERR" && $2 != "ERR" { if (b[$1] == $2) s++; else c++ }
             END { print c + 0, s + 0 }' "$b" "$a")
  read -r changed same <<<"$res"
  printf '\n  %-16s %s %s/%s\n' "New exit IP" "$(bar "$changed" "$total" 30)" "$changed" "$total"
  printf '  %-16s %s %s/%s\n' "Same exit IP" "$(bar "$same" "$total" 30)" "$same" "$total"
  printf '  %-16s %s %s/%s\n\n' "Failed probes" "$(bar $(( total - changed - same )) "$total" 30)" "$(( total - changed - same ))" "$total"
  info "NEWNYM builds fresh circuits but Tor can pick the same exit again (more likely with a country filter)."
  rm -f "$b" "$a"
  return 0
}

# test unique [N] [port|host:port]: N parallel requests, shared identity vs unique SOCKS username
test_unique() {
  local n=${1:-10} ep=${2:-} list=() out
  [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 2 ] || die "usage: $PROG test unique [N>=2] [port|host:port]"
  if [ -z "$ep" ]; then
    if lb_enabled; then ep="$(lb_get bind):$(lb_get port)"
    else
      mapfile -t list < <(existing)
      [ "${#list[@]}" -gt 0 ] || die "no instances"
      ep="127.0.0.1:${list[0]}"
    fi
  elif [[ "$ep" =~ ^[0-9]+$ ]]; then ep="127.0.0.1:$ep"; fi
  banner "${n} parallel requests through ${ep}"
  out=$(mktemp)
  fire_requests "$n" "$ep" shared "$out" "Shared"
  printf '\n  %sSame identity (no SOCKS username)%s\n' "$B" "$X"
  report_ips "$n" "$out"
  printf '\n'
  fire_requests "$n" "$ep" unique "$out" "Unique"
  printf '\n  %sUnique SOCKS username per request%s\n' "$B" "$X"
  report_ips "$n" "$out"
  printf '\n'
  rm -f "$out"
  return 0
}

# test gateway [N]: no username should rotate, one username should stick
test_gateway() {
  local n=${1:-10} ep out
  [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 2 ] || die "usage: $PROG gateway test [N>=2]"
  gateway_enabled || die "gateway is off (run: sudo $PROG gateway on)"
  ep="$(gw_get bind):$(gw_get port)"
  banner "${n} requests through the gateway ${ep}"
  out=$(mktemp)
  fire_requests "$n" "$ep" shared "$out" "Rotating"
  printf '\n  %sNo username (expect many IPs)%s\n' "$B" "$X"
  report_ips "$n" "$out"
  printf '\n'
  fire_requests "$n" "$ep" fixed "$out" "Sticky"
  printf '\n  %sSame username (expect 1 IP)%s\n' "$B" "$X"
  report_ips "$n" "$out"
  printf '\n'
  rm -f "$out"
  return 0
}

cmd_test() {
  case "${1:-}" in
    ""|pool)  test_pool ;;
    rotate)   shift; test_rotate "${1:-all}" ;;
    unique)   shift; test_unique "${1:-10}" "${2:-}" ;;
    *) die "usage: $PROG test [rotate [port|all] | unique [N] [port]]" ;;
  esac
}
