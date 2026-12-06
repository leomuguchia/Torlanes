# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# cli.sh - help text and command dispatch
# Sourced by bin/torlanes; not meant to be run directly.

usage() {
  banner "scalable isolated Tor SOCKS proxies for parallel workloads"
  cat <<EOT
  ${B}sudo $PROG up <N> [-c CC]${X}     create/start N instances (scales up or down), optional exit country
  ${B}sudo $PROG down${X}               remove every instance
  ${B}sudo $PROG country [CC|off]${X}   show or change the exit country (e.g. us or de,gb)
  ${B}sudo $PROG status [-v|-w|-s]${X}  health heatmap (-v table, -w live, -s one-line)
  ${B}sudo $PROG rotate [port|all]${X}  request new circuits
  ${B}sudo $PROG test${X}               check exit IPs and countries
  ${B}sudo $PROG test rotate [port]${X} exit IP before and after NEWNYM
  ${B}$PROG test unique [N] [port]${X}  N parallel requests: shared identity vs unique username
  ${B}sudo $PROG gateway on|off|sync|status|test${X}  one rotating endpoint (127.0.0.1:${GW_PORT})
  ${B}sudo $PROG gateway spread on|off|status|usable${X}  no shared IP or /24 between live requests
  ${B}sudo $PROG lb on|off|sync|status|test${X}  legacy: plain HAProxy balancer, no rotation (removed in 2.0)
  ${B}$PROG update [--check] [-y]${X}   check for and install a newer release
  ${B}$PROG doctor [--live]${X}         check this machine, the pool and the gateway (read-only)

  ${D}Worker i uses SOCKS port ${START_PORT}+i. Through the gateway: no username rotates, a username sticks.
  Env: GW_WAIT GW_MAX_WAITING GW_IDLE START_PORT CTRL_BASE BATCH BATCH_SLEEP BOOT_TIMEOUT TEST_PAR ROTATE_WAIT LB_PORT LB_ALGO NO_COLOR${X}

EOT
}

main() {
  ui_init
  case "${1:-}" in
    up|scale)          shift; cmd_up "$@" ;;
    down)              cmd_down ;;
    country)           shift; cmd_country "${1:-}" ;;
    status)            shift; cmd_status "$@" ;;
    rotate)            shift; cmd_rotate "${1:-all}" ;;
    test)              shift; cmd_test "$@" ;;
    gateway)           shift; cmd_gateway "$@" ;;
    lb)                shift; cmd_lb "$@" ;;
    update)            shift; cmd_update "$@" ;;
    doctor)            shift; cmd_doctor "$@" ;;
    -V|--version|version) echo "torlanes ${VERSION}" ;;
    -h|--help|help)    usage ;;
    *)                 usage; exit 1 ;;
  esac
}
