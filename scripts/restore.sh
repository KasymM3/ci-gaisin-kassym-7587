#!/usr/bin/env bash
set -euo pipefail

if (( $# != 2 )) || [[ "$1" != s3://* || ! "$2" =~ ^[a-z][a-z0-9_]{2,62}$ || "$2" == campus ]]; then
    printf 'Usage: %s s3://bucket/backups/file.dump new_database_name\n' "$0" >&2
    exit 2
fi

if [[ -r /opt/campus/operations.env ]]; then
    set -a
    source /opt/campus/operations.env
    set +a
fi
: "${RTO_SECONDS:?Set the recovery time objective in seconds}"

umask 077
dump=$(mktemp)
trap 'rm -f -- "$dump"' EXIT
start=$SECONDS
timeout "$RTO_SECONDS" aws s3 cp --only-show-errors "$1" "$dump"

remaining=$((RTO_SECONDS - SECONDS + start))
(( remaining > 0 ))
# createdb fails if the target exists. Restore is transactional.
timeout "$remaining" runuser -u postgres -- createdb "$2"
remaining=$((RTO_SECONDS - SECONDS + start))
(( remaining > 0 ))
timeout "$remaining" runuser -u postgres -- pg_restore --single-transaction --exit-on-error \
    --dbname="$2" < "$dump"
runuser -u postgres -- psql -XAt -v ON_ERROR_STOP=1 -d "$2" -c 'SELECT count(*) FROM public.items'
elapsed=$((SECONDS - start))
printf 'Elapsed %s seconds of %s allowed\n' "$elapsed" "$RTO_SECONDS"
(( elapsed <= RTO_SECONDS ))
