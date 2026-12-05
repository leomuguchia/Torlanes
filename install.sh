#!/usr/bin/env bash
# Install or remove torlanes. Usage: sudo ./install.sh [install|uninstall]
# Env: PREFIX (default /usr/local), DESTDIR (for packaging)
set -euo pipefail

PREFIX=${PREFIX:-/usr/local}
DESTDIR=${DESTDIR:-}
here=$(cd "$(dirname "$0")" && pwd)

case "${1:-install}" in
  install)
    install -d "$DESTDIR$PREFIX/bin" "$DESTDIR$PREFIX/lib/torlanes"
    install -m 755 "$here/bin/torlanes" "$DESTDIR$PREFIX/bin/torlanes"
    install -m 644 "$here"/lib/*.sh "$here"/lib/*.py "$DESTDIR$PREFIX/lib/torlanes/"
    echo "installed to $PREFIX - try: sudo torlanes up 10"
    # refresh a running gateway so it picks up the new script
    if [ -z "$DESTDIR" ] && [ -f /etc/systemd/system/torlanes-gateway.service ]; then
      "$PREFIX/bin/torlanes" gateway sync || true
    fi
    ;;
  uninstall)
    rm -f "$DESTDIR$PREFIX/bin/torlanes"
    rm -rf "$DESTDIR$PREFIX/lib/torlanes"
    echo "removed from $PREFIX"
    ;;
  *)
    echo "usage: $0 [install|uninstall]" >&2
    exit 1
    ;;
esac
