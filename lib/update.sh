# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# update.sh - check for and install a newer release
# Sourced by bin/torlanes; not meant to be run directly.
# Only runs when you ask: torlanes never checks for updates on its own.

TORLANES_REPO=${TORLANES_REPO:-leomuguchia/Torlanes}
TORLANES_API=${TORLANES_API:-https://api.github.com}

# ver_gt A B: true when A is a newer x.y.z than B
ver_gt() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]; }

# stdin: GitHub release JSON -> version without the leading v
tag_from_json() { sed -n 's/.*"tag_name": *"v\{0,1\}\([^"]*\)".*/\1/p' | head -1; }

latest_version() {
  curl -fsSL --max-time 15 -H 'Accept: application/vnd.github+json' \
    "${TORLANES_API}/repos/${TORLANES_REPO}/releases/latest" | tag_from_json
}

cmd_update() {
  local check=0 yes=0 latest prefix tmp
  while [ $# -gt 0 ]; do
    case "$1" in
      --check) check=1 ;;
      -y|--yes) yes=1 ;;
      *) die "usage: $PROG update [--check] [-y]" ;;
    esac
    shift
  done
  banner "update"
  latest=$(latest_version) || die "could not read the latest release from GitHub (offline, rate limited, or none published yet)"
  [ -n "$latest" ] || die "no release found for ${TORLANES_REPO}"
  if ! ver_gt "$latest" "$VERSION"; then ok "up to date (v${VERSION})"; return 0; fi
  info "v${VERSION} -> v${latest}   changelog: https://github.com/${TORLANES_REPO}/blob/v${latest}/CHANGELOG.md"
  if [ "$check" = 1 ]; then info "run: sudo $PROG update"; return 0; fi
  need_root
  case "$TORLANES_LIB" in
    */lib/torlanes) prefix=${TORLANES_LIB%/lib/torlanes} ;;
    *) die "running from a source checkout, not an install. Use: git pull && sudo ./install.sh" ;;
  esac
  if [ "$yes" != 1 ]; then
    [ -t 0 ] || die "not a terminal: pass -y to confirm"
    read -r -p "  Install v${latest} into ${prefix}? [y/N] " ans
    [[ "$ans" =~ ^[Yy]$ ]] || { info "cancelled"; return 0; }
  fi
  tmp=$(mktemp -d)
  curl -fsSL --max-time 60 -o "${tmp}/src.tar.gz" "https://github.com/${TORLANES_REPO}/archive/refs/tags/v${latest}.tar.gz" \
    || die "download failed"
  tar -xzf "${tmp}/src.tar.gz" -C "$tmp" --strip-components=1 --exclude=src.tar.gz
  [ -f "${tmp}/install.sh" ] || die "downloaded archive has no install.sh"
  PREFIX="$prefix" bash "${tmp}/install.sh" install
  rm -rf "$tmp"
  ok "updated to v${latest}"
}
