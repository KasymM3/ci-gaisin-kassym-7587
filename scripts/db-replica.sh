#!/usr/bin/env bash
set -euo pipefail

prepare_db_disk
install_credcheck
password=$(read_db_secret "$REPLICATION_PARAMETER")
passfile=/var/lib/pgsql/.campus-replication-pass
printf '%s:5432:replication:replication:%s\n' "$PRIMARY_HOST" "$password" > "$passfile"
chown postgres:postgres "$passfile"
chmod 0600 "$passfile"
unset password

if [[ ! -f "$PGDATA/PG_VERSION" ]]; then
    connection="host=$PRIMARY_HOST port=5432 user=replication sslmode=require connect_timeout=5 passfile=$passfile"
    for attempt in {1..60}; do
        staging=$(mktemp -d "$mount_point/basebackup.XXXXXX")
        trap 'rm -rf -- "$staging"' EXIT
        chown postgres:postgres "$staging"
        if runuser -u postgres -- pg_basebackup --no-password --write-recovery-conf \
            --checkpoint=fast --wal-method=stream -D "$staging" -d "$connection"; then
            mv -T "$staging" "$PGDATA"
            break
        fi
        rm -rf -- "$staging"
        sleep 10
    done
    test -f "$PGDATA/standby.signal"
elif [[ ! -f "$PGDATA/standby.signal" ]]; then
    printf 'This replica has already been promoted. Rebuild replication explicitly.\n' >&2
    exit 1
fi

configure_postgres
systemctl enable --now postgresql
