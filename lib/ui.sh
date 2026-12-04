# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# ui.sh - colors, glyphs, progress bars and message helpers
# Sourced by bin/torlanes; not meant to be run directly.

IS_TTY=0; [ -t 1 ] && IS_TTY=1
E=$'\033'
if [ "$IS_TTY" = 1 ] && [ -z "${NO_COLOR:-}" ]; then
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

# Call once from main: hides the cursor and always restores it on exit.
ui_init() {
  if [ "$IS_TTY" = 1 ]; then
    printf '%s' "${E}[?25l"
    trap 'printf "%s" "${E}[?25h"' EXIT
    trap 'printf "\n"; exit 130' INT TERM
  fi
}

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
