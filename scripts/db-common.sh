#!/usr/bin/env bash
set -euo pipefail

PGDATA=/var/lib/pgsql/campus-data/data
mount_point=/var/lib/pgsql/campus-data
export PGHOST=/var/run/postgresql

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

install_credcheck() (
    local source_dir commit checksum
    dnf install -y gcc make postgresql17-server-devel
    command -v pg_config >/dev/null
    [[ -f "$(pg_config --pgxs)" ]]

    commit=ac9127dfe0892579a42bd2255638f9948074a151 # credcheck v6.0
    checksum=829d2b5fd42ebb7760f2a58554ff0a6a11c115f948a195b345cb2b20367707b8
    source_dir=$(mktemp -d)
    trap 'rm -rf -- "$source_dir"' EXIT
    cd "$source_dir"
    curl --fail --silent --show-error --location --retry 4 \
        "https://codeload.github.com/HexaCluster/credcheck/tar.gz/$commit" \
        --output credcheck.tar.gz
    printf '%s  credcheck.tar.gz\n' "$checksum" | sha256sum --check --status
    tar -xzf credcheck.tar.gz --strip-components=1
    make with_llvm=no
    make with_llvm=no install
)

configure_postgres() {
    local minimum_symbols=0 cert_dir=/etc/campus-db/tls
    if [[ "$PASSWORD_REQUIRE_SYMBOL" == true ]]; then
        minimum_symbols=1
    fi
    install -d -m 0755 /etc/campus-db
    install -d -m 0700 -o postgres -g postgres "$cert_dir"
    if [[ ! -s "$cert_dir/server.key" || ! -s "$cert_dir/server.crt" ]]; then
        openssl req -new -x509 -nodes -days 365 -newkey rsa:2048 -subj "/CN=$LOCAL_HOST" \
            -keyout "$cert_dir/server.key" -out "$cert_dir/server.crt"
    fi
    chown postgres:postgres "$cert_dir/server.key" "$cert_dir/server.crt"
    chmod 0600 "$cert_dir/server.key"

    cat > "$PGDATA/campus.conf" <<CONF
listen_addresses = 'localhost,$LOCAL_HOST'
unix_socket_directories = '$PGHOST'
password_encryption = 'scram-sha-256'
ssl = on
ssl_cert_file = '$cert_dir/server.crt'
ssl_key_file = '$cert_dir/server.key'
wal_level = replica
max_wal_senders = 5
hot_standby = on
wal_keep_size = '256MB'
shared_preload_libraries = 'credcheck'
credcheck.password_min_length = $PASSWORD_MIN_LENGTH
credcheck.password_min_special = $minimum_symbols
credcheck.encrypted_password_allowed = off
credcheck.no_password_logging = on
CONF
    if ! grep -Fxq "include = 'campus.conf'" "$PGDATA/postgresql.conf"; then
        printf "\ninclude = 'campus.conf'\n" >> "$PGDATA/postgresql.conf"
    fi

    {
        printf 'local all postgres peer\n'
        printf 'local campus postgres_exporter peer\n'
        printf 'hostssl campus app_rw,app_ro 127.0.0.1/32 scram-sha-256\n'
        for network in $APP_CIDRS; do
            printf 'hostssl campus admin,app_rw,app_ro %s scram-sha-256\n' "$network"
        done
        printf 'hostssl replication replication %s/32 scram-sha-256\n' "$REPLICA_HOST"
    } > "$PGDATA/pg_hba.conf"
    chown postgres:postgres "$PGDATA/campus.conf" "$PGDATA/pg_hba.conf"
}
