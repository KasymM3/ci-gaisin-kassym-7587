#!/usr/bin/env bash
set -euo pipefail

PGDATA=/var/lib/pgsql/campus-data/data
mount_point=/var/lib/pgsql/campus-data

read_db_secret() {
    local parameter=$1 value
    for attempt in {1..20}; do
        if value=$(aws ssm get-parameter --name "$parameter" --with-decryption \
            --query Parameter.Value --output text 2>/dev/null); then
            if (( ${#value} < PASSWORD_MIN_LENGTH )) ||
                [[ "$PASSWORD_REQUIRE_SYMBOL" == true && ! "$value" =~ [[:punct:]] ]]; then
                printf 'Password policy failed for %s\n' "$parameter" >&2
                return 1
            fi
            printf '%s' "$value"
            return
        fi
        sleep 5
    done
    return 1
}

prepare_db_disk() {
    local device uuid
    dnf install -y postgresql17-server xfsprogs openssl
    for attempt in {1..60}; do
        device=$(lsblk -dnpo NAME,SERIAL | awk -v serial="${VOLUME_ID//-/}" '$2 == serial {print $1}')
        [[ -b "$device" ]] && break
        sleep 5
    done
    [[ -b "$device" ]] || return 1
    if ! blkid "$device" >/dev/null; then
        mkfs.xfs "$device"
    fi
    uuid=$(blkid -s UUID -o value "$device")
    install -d "$mount_point"
    if ! grep -Fq "UUID=$uuid " /etc/fstab; then
        printf 'UUID=%s %s xfs defaults,nofail 0 2\n' "$uuid" "$mount_point" >> /etc/fstab
    fi
    mountpoint -q "$mount_point" || mount "$mount_point"
    chown postgres:postgres "$mount_point"
    chmod 0700 "$mount_point"

    install -d /etc/systemd/system/postgresql.service.d
    cat > /etc/systemd/system/postgresql.service.d/data.conf <<CONF
[Unit]
RequiresMountsFor=$mount_point
[Service]
Environment=PGDATA=$PGDATA
CONF
    systemctl daemon-reload

    printf 'AWS_DEFAULT_REGION=%s\nBUCKET=%s\nRTO_SECONDS=%s\n' \
        "$AWS_DEFAULT_REGION" "$BUCKET" "$RTO_SECONDS" > /opt/campus/operations.env
}

configure_postgres() {
    if [[ ! -f "$PGDATA/server.key" ]]; then
        openssl req -new -x509 -nodes -days 365 -newkey rsa:2048 -subj "/CN=$LOCAL_HOST" \
            -keyout "$PGDATA/server.key" -out "$PGDATA/server.crt"
    fi
    chown postgres:postgres "$PGDATA/server.key" "$PGDATA/server.crt"
    chmod 0600 "$PGDATA/server.key"

    cat > "$PGDATA/campus.conf" <<CONF
listen_addresses = 'localhost,$LOCAL_HOST'
password_encryption = 'scram-sha-256'
ssl = on
wal_level = replica
max_wal_senders = 4
wal_keep_size = '256MB'
CONF
    if ! grep -Fxq "include = 'campus.conf'" "$PGDATA/postgresql.conf"; then
        printf "\ninclude = 'campus.conf'\n" >> "$PGDATA/postgresql.conf"
    fi

    {
        printf 'local all postgres peer\n'
        for network in $APP_CIDRS; do
            printf 'hostssl campus admin,app_rw,app_ro %s scram-sha-256\n' "$network"
        done
        printf 'hostssl replication replication %s/32 scram-sha-256\n' "$REPLICA_HOST"
    } > "$PGDATA/pg_hba.conf"
    chown postgres:postgres "$PGDATA/campus.conf" "$PGDATA/pg_hba.conf"
}
