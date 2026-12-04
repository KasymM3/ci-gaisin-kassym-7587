#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" != --primary-stopped || $# != 1 ]]; then
    printf 'Fence the former primary first. Run on the replica with --primary-stopped.\n' >&2
    exit 2
fi
if [[ -r /opt/campus/operations.env ]]; then
    source /opt/campus/operations.env
fi
: "${RTO_SECONDS:?Set the recovery time objective in seconds}"

start=$SECONDS
timeout "$RTO_SECONDS" runuser -u postgres -- psql -XAt -v ON_ERROR_STOP=1 -d postgres \
    -c "SELECT CASE WHEN pg_is_in_recovery() THEN pg_promote(true, $RTO_SECONDS) ELSE true END" |
    grep -qx t
printf 'Promoted in %s seconds. Update the app endpoint and verify a write within %s seconds of outage.\n' \
    "$((SECONDS - start))" "$RTO_SECONDS"
