#!/usr/bin/env bash

install_postgres_exporter() (
    local work_dir version checksum archive
    version=0.21.1
    checksum=a52fb28b0ae9975b75fb7eb55458941a5960ff05b16d9375816f9c7266c89828
    archive="postgres_exporter-$version.linux-arm64"
    work_dir=$(mktemp -d)
    trap 'rm -rf -- "$work_dir"' EXIT
    cd "$work_dir"
    curl --fail --silent --show-error --location --retry 4 \
        "https://github.com/prometheus-community/postgres_exporter/releases/download/v$version/$archive.tar.gz" \
        --output "$archive.tar.gz"
    printf '%s  %s.tar.gz\n' "$checksum" "$archive" | sha256sum --check --status
    tar -xzf "$archive.tar.gz" "$archive/postgres_exporter"
    install -m 0755 "$archive/postgres_exporter" /usr/local/bin/postgres_exporter
)

configure_db_monitoring() {
    dnf install -y amazon-cloudwatch-agent
    cat > /etc/campus-db/cloudwatch.json <<CONF
{
  "agent": { "metrics_collection_interval": 60 },
  "metrics": {
    "namespace": "$RESOURCE_PREFIX/Database",
    "append_dimensions": { "InstanceId": "\${aws:InstanceId}" },
    "metrics_collected": {
      "mem": { "measurement": ["used_percent"] },
      "disk": {
        "resources": ["$mount_point"],
        "measurement": ["used_percent"],
        "drop_device": true
      }
    }
  }
}
CONF
    /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
        -a fetch-config -m ec2 -c file:/etc/campus-db/cloudwatch.json -s

    install_postgres_exporter
    if ! id postgres_exporter >/dev/null 2>&1; then
        useradd --system --no-create-home --shell /sbin/nologin postgres_exporter
    fi
    cat > /etc/systemd/system/campus-postgres-exporter.service <<UNIT
[Unit]
Description=Prometheus PostgreSQL exporter
Requires=postgresql.service
After=postgresql.service

[Service]
User=postgres_exporter
Environment="DATA_SOURCE_NAME=host=$PGHOST dbname=campus user=postgres_exporter sslmode=disable"
ExecStart=/usr/local/bin/postgres_exporter --web.listen-address=127.0.0.1:9187
Restart=on-failure
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload
    systemctl enable --now campus-postgres-exporter
}
