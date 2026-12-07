#!/usr/bin/env bash
set -euo pipefail
: "$RESOURCE_PREFIX" "$AWS_DEFAULT_REGION"

agent_config=/etc/campus-db/cloudwatch.json
for ((attempt=0; attempt<90; attempt++)); do
    if [[ -s "$agent_config" ]] && systemctl is-active --quiet campus-postgres-exporter; then
        break
    fi
    sleep 5
done
test -s "$agent_config"
systemctl is-active --quiet campus-postgres-exporter
pgdata=$(runuser -u postgres -- psql -d campus -Atqc 'SHOW data_directory')
token=$(curl -fsS --retry 3 -X PUT http://169.254.169.254/latest/api/token \
    -H 'X-aws-ec2-metadata-token-ttl-seconds: 60')
private_ip=$(curl -fsS -H "X-aws-ec2-metadata-token: $token" http://169.254.169.254/latest/meta-data/local-ipv4)
instance=$(curl -fsS -H "X-aws-ec2-metadata-token: $token" http://169.254.169.254/latest/meta-data/instance-id)

python3 - "$agent_config" "$pgdata" "$RESOURCE_PREFIX" <<'PY'
import json
import sys
from pathlib import Path

path, pgdata, prefix = sys.argv[1:]
config = json.loads(Path(path).read_text())
config["logs"] = {"logs_collected": {"files": {"collect_list": [
    {"file_path": f"{pgdata}/log/postgresql-*.log", "log_group_name": f"/{prefix}/postgresql",
     "log_stream_name": "{instance_id}"}
]}}}
destination = Path(path)
temporary = destination.with_suffix(".tmp")
temporary.write_text(json.dumps(config, indent=2) + "\n")
temporary.replace(destination)
PY
/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
    -a fetch-config -m ec2 -c "file:$agent_config" -s

install -d /etc/systemd/system/campus-postgres-exporter.service.d
cat >/etc/systemd/system/campus-postgres-exporter.service.d/monitoring.conf <<UNIT
[Service]
ExecStart=
ExecStart=/usr/local/bin/postgres_exporter --web.listen-address=$private_ip:9187
UNIT

cat >/opt/campus/publish-db-metrics.sh <<'METRICS'
#!/usr/bin/env bash
set -euo pipefail
: "$INSTANCE_ID" "$RESOURCE_PREFIX"

query() {
    runuser -u postgres -- psql -d campus -Atq -v ON_ERROR_STOP=1 -c "$1"
}

connections=$(query "SELECT count(*) FROM pg_stat_activity WHERE backend_type = 'client backend';")
metrics=("MetricName=DatabaseConnections,Dimensions=[{Name=InstanceId,Value=$INSTANCE_ID}],Value=$connections,Unit=Count")
if [[ $(query 'SELECT pg_is_in_recovery();') == t ]]; then
    # A caught-up idle replica must report zero. A disconnected receiver stops reporting lag.
    lag=$(query "SELECT CASE WHEN pg_last_wal_receive_lsn() = pg_last_wal_replay_lsn() THEN 0
        ELSE GREATEST(0, EXTRACT(EPOCH FROM clock_timestamp() - pg_last_xact_replay_timestamp())) END
        FROM pg_stat_wal_receiver WHERE status = 'streaming';")
    if [[ -n "$lag" ]]; then
        metrics+=("MetricName=ReplicationLagSeconds,Dimensions=[{Name=InstanceId,Value=$INSTANCE_ID}],Value=$lag,Unit=Seconds")
    fi
fi
aws cloudwatch put-metric-data --namespace "$RESOURCE_PREFIX/Database" --metric-data "${metrics[@]}"
METRICS
chmod 0700 /opt/campus/publish-db-metrics.sh

cat >/etc/systemd/system/campus-db-telemetry.service <<UNIT
[Unit]
Description=Publish PostgreSQL telemetry to CloudWatch
After=postgresql.service network-online.target

[Service]
Type=oneshot
Environment=RESOURCE_PREFIX=$RESOURCE_PREFIX
Environment=AWS_DEFAULT_REGION=$AWS_DEFAULT_REGION
Environment=INSTANCE_ID=$instance
ExecStart=/opt/campus/publish-db-metrics.sh
NoNewPrivileges=true
UNIT

cat >/etc/systemd/system/campus-db-telemetry.timer <<'UNIT'
[Unit]
Description=Collect PostgreSQL CloudWatch counters each minute

[Timer]
OnCalendar=minutely
AccuracySec=5s

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl restart campus-postgres-exporter
systemctl enable --now campus-db-telemetry.timer
systemctl start campus-db-telemetry.service
