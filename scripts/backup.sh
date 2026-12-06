#!/usr/bin/env bash
set -euo pipefail

: "${BUCKET:?Set the destination S3 bucket}"
umask 077
dump=$(mktemp)
trap 'rm -f -- "$dump"' EXIT

pg_dump --username=postgres --format=custom --no-password --file="$dump" campus
pg_restore --list "$dump" >/dev/null

key="backups/campus-$(date -u +%Y%m%dT%H%M%SZ)-$(openssl rand -hex 8).dump"
aws s3 cp --only-show-errors "$dump" "s3://$BUCKET/$key"
uploaded_bytes=$(aws s3api head-object --bucket "$BUCKET" --key "$key" \
    --query ContentLength --output text)
test "$uploaded_bytes" = "$(stat --format=%s "$dump")"
printf 'Verified %s bytes at s3://%s/%s\n' "$uploaded_bytes" "$BUCKET" "$key"
