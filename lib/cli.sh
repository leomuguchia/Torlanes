# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# cli.sh - help text and command dispatch
# Sourced by bin/torlanes; not meant to be run directly.

usage() {
  banner "scalable isolated Tor SOCKS proxies for parallel workloads"
  cat <<EOF
  ${B}sudo $PROG up <N>${X}             create/start N instances (scales up or down)
  ${B}sudo $PROG down${X}               remove every instance
  ${B}sudo $PROG status [-v|-w|-s]${X}  health heatmap (-v table, -w live, -s one-line)
  ${B}sudo $PROG rotate [port|all]${X}  request new circuits
  ${B}sudo $PROG test${X}               check exit IPs
  ${B}sudo $PROG lb on|off|sync|status|test${X}  one load-balanced endpoint (127.0.0.1:${LB_PORT})

  ${D}Worker i uses SOCKS port ${START_PORT}+i.
  Env: START_PORT CTRL_BASE BATCH BATCH_SLEEP BOOT_TIMEOUT LB_PORT LB_ALGO NO_COLOR${X}

EOF
}

main() {
  ui_init
  case "${1:-}" in
    up|scale)          shift; cmd_up "${1:-}" ;;
    down)              cmd_down ;;
    status)            shift; cmd_status "$@" ;;
    rotate)            shift; cmd_rotate "${1:-all}" ;;
    test)              cmd_test ;;
    lb)                shift; cmd_lb "$@" ;;
    -V|--version|version) echo "torlanes ${VERSION}" ;;
    -h|--help|help)    usage ;;
    *)                 usage; exit 1 ;;
  esac
}
