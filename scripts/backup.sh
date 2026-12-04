#!/usr/bin/env bash
set -euo pipefail

: "${BUCKET:?Set the destination S3 bucket}"
umask 077
dump=$(mktemp)
trap 'rm -f -- "$dump"' EXIT

runuser -u postgres -- pg_dump --format=custom --no-password campus > "$dump"
destination="s3://$BUCKET/backups/campus-$(date -u +%Y%m%dT%H%M%SZ).dump"
aws s3 cp --only-show-errors "$dump" "$destination"
printf '%s\n' "$destination"
