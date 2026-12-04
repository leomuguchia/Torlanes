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
INST_BASE=/etc/tor/instances
VERSION=1.0
