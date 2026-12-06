# shellcheck shell=bash
# shellcheck disable=SC2154,SC2034
# config.sh - defaults and environment overrides
# Sourced by bin/torlanes; not meant to be run directly.

START_PORT=${START_PORT:-9050}
CTRL_BASE=${CTRL_BASE:-9150}        # control port = CTRL_BASE + (socks_port - START_PORT)
BATCH=${BATCH:-10}                  # instances launched per batch
BATCH_SLEEP=${BATCH_SLEEP:-5}       # pause between batches (seconds)
BOOT_TIMEOUT=${BOOT_TIMEOUT:-300}   # max wait for bootstrap (seconds)
TEST_PAR=${TEST_PAR:-10}            # parallel probes during `test`
ROTATE_WAIT=${ROTATE_WAIT:-11}      # `test rotate` wait after NEWNYM (Tor limits it to ~1 per 10s)
INST_BASE=${INST_BASE:-/etc/tor/instances}
TOR_DATA=${TOR_DATA:-/var/lib/tor-instances}
STATE_DIR=${STATE_DIR:-/etc/torlanes}   # saved exit-country filter
GEOIP=${GEOIP:-/usr/share/tor/geoip}    # Tor's own country db
VERSION=1.1.1
