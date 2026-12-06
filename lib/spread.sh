# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# spread.sh - spread mode: concurrent requests never share an exit IP or /24 neighborhood
# Sourced by bin/torlanes; not meant to be run directly.

GW_WAIT=${GW_WAIT:-10}               # seconds a request waits for a free instance
GW_MAX_WAITING=${GW_MAX_WAITING:-100}
GW_IDLE=${GW_IDLE:-300}              # seconds before a silent tunnel is dropped

spread_conf() { echo "${STATE_DIR}/spread.conf"; }
bucket_dir()  { echo "${STATE_DIR}/buckets"; }
spread_on()  { [ -f "$(spread_conf)" ]; }
spread_get()  { sed -n "s/^$1=//p" "$(spread_conf)" 2>/dev/null | head -1 || true; }

# "a.b.c.0/24,..." assigned to a port, empty when none
bucket_get() {
  spread_on || return 0
  cat "$(bucket_dir)/${1:-none}" 2>/dev/null || true
}
group_dir()  { echo "${STATE_DIR}/groups"; }
group_get()  { cat "$(group_dir)/$1" 2>/dev/null || true; }
bucket_clear() { rm -rf "$(bucket_dir)" "$(group_dir)"; }

# "ip bandwidth" for every usable exit (Exit, Fast, not BadExit) in the consensus
consensus_exits() {
  awk 'function emit() { if (ok) print ip, bw; ok = 0 }
       /^r /{ emit(); ip = $6; bw = 0 }
       /^s /{ ok = ($0 ~ / Exit( |$)/ && $0 !~ /BadExit/ && $0 ~ / Fast( |$)/) }
       /^w /{ if (match($0, /Bandwidth=[0-9]+/)) bw = substr($0, RSTART + 10, RLENGTH - 10) }
       END  { emit() }' "$1"
}

# "ip bandwidth" per exit address, limited to the exit country filter
exit_ips() {
  local f cc all keep
  f=$(consensus_file)
  [ -n "$f" ] && [ -r "$f" ] || return 1
  cc=$(get_country)
  all=$(consensus_exits "$f")
  if [ -n "$cc" ]; then
    keep=$(awk '{print $1}' <<<"$all" | geo_lookup | awk -v w=",$cc," 'index(w, "," $2 ",") {print $1}')
    all=$(awk 'NR == FNR { k[$1] = 1; next } ($1 in k)' <(echo "$keep") <(echo "$all"))
  fi
  awk 'NF == 2 { t[$1] += $2 + 1 } END { for (i in t) print i, t[i] }' <<<"$all" | sort -k2,2nr -k1,1
}

# stdin: "ip bandwidth" heaviest first. $1 = instances.
# stdout: one "group list" line per instance that gets exits. No address is ever in two lines.
#   enough /24s:  each /24 goes to exactly one line, and every line is its own group
#   too few /24s: busy /24s are split by address; those lines share a group (their /24)
pack_buckets() {
  awk -v n="$1" '
    NF == 2 {
      split($1, a, "."); s = a[1] "." a[2] "." a[3] ".0/24"
      if (!(s in load)) order[++ns] = s
      load[s] += $2; cnt[s]++; ip[s, cnt[s]] = $1; bw[s, cnt[s]] = $2
    }
    END {
      for (i = 2; i <= ns; i++) {                       # heaviest /24 first
        s = order[i]
        for (j = i - 1; j >= 1 && (load[order[j]] < load[s] || (load[order[j]] == load[s] && order[j] > s)); j--)
          order[j + 1] = order[j]
        order[j + 1] = s
      }
      if (ns >= n) {
        for (i = 1; i <= ns; i++) {
          s = order[i]
          if (used < n) b = ++used
          else { b = 1; for (j = 2; j <= used; j++) if (tot[j] < tot[b]) b = j }
          tot[b] += load[s]
          list[b] = (list[b] == "" ? s : list[b] "," s)
        }
        for (b = 1; b <= used; b++) print "b" b, list[b]
        exit
      }
      for (i = 1; i <= ns; i++) k[order[i]] = 1
      for (extra = n - ns; extra > 0; extra--) {
        best = ""
        for (i = 1; i <= ns; i++) {
          s = order[i]
          if (k[s] < cnt[s] && (best == "" || load[s] / k[s] > load[best] / k[best])) best = s
        }
        if (best == "") break
        k[best]++
      }
      for (i = 1; i <= ns; i++) {
        s = order[i]
        if (k[s] == 1) { print s, s; continue }
        split("", part); split("", w)
        for (x = 1; x <= cnt[s]; x++) {
          b = 1; for (j = 2; j <= k[s]; j++) if (w[j] < w[b]) b = j
          w[b] += bw[s, x]
          part[b] = (part[b] == "" ? ip[s, x] : part[b] "," ip[s, x])
        }
        for (b = 1; b <= k[s]; b++) print s, part[b]
      }
    }'
}

# Recompute bucket files for the existing instances. Fails without a consensus.
# buckets/<port> holds the ExitNodes list, groups/<port> the group name.
write_buckets() {
  local ports=() lines=() ips i
  mapfile -t ports < <(existing)
  bucket_clear
  [ "${#ports[@]}" -gt 0 ] || return 0
  ips=$(exit_ips) || return 1
  mapfile -t lines < <(pack_buckets "${#ports[@]}" <<<"$ips")
  mkdir -p "$(bucket_dir)" "$(group_dir)"
  for i in "${!lines[@]}"; do
    echo "${lines[$i]#* }" > "$(bucket_dir)/${ports[$i]}"
    echo "${lines[$i]%% *}" > "$(group_dir)/${ports[$i]}"
  done
}

bucket_count() { { find "$(bucket_dir)" -type f 2>/dev/null || true; } | wc -l; }

# "spread=N neighbors=M": how many requests can run at once, by default and with neighbors allowed
usable_counts() {
  awk 'NF { m++; g = (NF > 1 ? $2 : $1); if (!(g in s)) { s[g] = 1; d++ } }
       END { printf "spread=%d neighbors=%d\n", d, m }' "$GW_PORTS" 2>/dev/null || echo "spread=0 neighbors=0"
}

# Rewrite every torrc (reloading changed instances)
apply_torrcs() {
  local p
  RELOADED=()
  for p in $(existing); do create_instance "$p"; done
  renew_reloaded
}

# Recompute buckets and push them to the instances
spread_refresh() {
  if ! write_buckets; then
    warn "no cached consensus: no subnet buckets, so the gateway has no usable instances"
  fi
  apply_torrcs
  local total n
  total=$(existing | wc -l); n=$(bucket_count)
  if [ "$n" -lt "$total" ]; then
    warn "only ${n} usable exit address(es) for ${total} instance(s)"
  fi
}

spread_enable() {
  need_root
  [ $# -eq 0 ] || die "usage: $PROG gateway spread on"
  gateway_enabled || die "gateway is off (run: sudo $PROG gateway on)"
  [[ "$GW_WAIT" =~ ^[0-9]+$ && "$GW_MAX_WAITING" =~ ^[0-9]+$ && "$GW_IDLE" =~ ^[0-9]+$ ]] \
    || die "GW_WAIT, GW_MAX_WAITING and GW_IDLE must be whole numbers"
  banner "spread mode"
  local subs
  subs=$(exit_ips) || die "no cached consensus yet (is the pool bootstrapped? see '$PROG status')"
  [ -n "$subs" ] || die "no usable exits match the current country filter"
  mkdir -p "$STATE_DIR"
  printf 'wait=%s\nmax_waiting=%s\nidle=%s\n' "$GW_WAIT" "$GW_MAX_WAITING" "$GW_IDLE" > "$(spread_conf)"
  gw_write_unit "$(gw_get port)" "$(gw_get bind)"
  systemctl daemon-reload
  gateway_sync
  systemctl restart torlanes-gateway.service
  ok "On. Concurrent requests: $(usable_counts)  (to allow neighbors: SOCKS password 'neighbors')"
}

# Remove the state and restore the plain country filter on every instance
spread_clear() {
  rm -f "$(spread_conf)"
  bucket_clear
  apply_torrcs
}

spread_disable() {
  need_root
  banner "spread mode"
  spread_on || { info "already off"; return 0; }
  spread_clear
  gw_write_unit "$(gw_get port)" "$(gw_get bind)"
  systemctl daemon-reload
  gateway_sync
  systemctl restart torlanes-gateway.service
  ok "Off"
}

spread_status() {
  banner "spread mode"
  spread_on || { info "off. Enable it with: sudo $PROG gateway spread on"; return 0; }
  local f p
  printf '  %-12s %ss\n' "Wait" "$(spread_get wait)"
  printf '  %-12s %ss\n' "Idle limit" "$(spread_get idle)"
  printf '  %-12s %s\n\n' "Usable" "$(usable_counts)"
  for f in "$(bucket_dir)"/*; do
    [ -f "$f" ] || continue
    p=${f##*/}
    printf '  %s  %s entr(ies), first %s\n' "$p" "$(tr ',' '\n' < "$f" | wc -l)" "$(cut -d, -f1 "$f")"
  done
}

cmd_spread() {
  case "${1:-status}" in
    on)     shift; spread_enable "$@" ;;
    off)    spread_disable ;;
    status) spread_status ;;
    usable) spread_on || die "spread mode is off"; usable_counts ;;
    *) die "usage: $PROG gateway spread on | off | status | usable" ;;
  esac
}
