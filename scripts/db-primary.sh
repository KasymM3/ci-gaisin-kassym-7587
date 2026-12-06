#!/usr/bin/env bash
set -euo pipefail

prepare_db_disk
install_credcheck
if [[ ! -f "$PGDATA/PG_VERSION" ]]; then
    install -d -m 0700 -o postgres -g postgres "$PGDATA"
    runuser -u postgres -- initdb -D "$PGDATA" --auth-local=peer --auth-host=scram-sha-256
fi
if [[ -e "$PGDATA/standby.signal" ]]; then
    printf 'Primary volume is configured as a standby. Reconcile the database roles before starting it.\n' >&2
    exit 1
fi
configure_postgres
systemctl enable --now postgresql

ADMIN_PASSWORD=$(read_db_secret "$ADMIN_PARAMETER")
APP_RW_PASSWORD=$(read_db_secret "$APP_RW_PARAMETER")
APP_RO_PASSWORD=$(read_db_secret "$APP_RO_PARAMETER")
REPLICATION_PASSWORD=$(read_db_secret "$REPLICATION_PARAMETER")
export ADMIN_PASSWORD APP_RW_PASSWORD APP_RO_PASSWORD REPLICATION_PASSWORD

if [[ $(runuser -u postgres -- psql -XAt -d postgres -c "SELECT 1 FROM pg_database WHERE datname='campus'") != 1 ]]; then
    runuser -u postgres -- createdb campus
fi
runuser -u postgres -p -- psql -X -v ON_ERROR_STOP=1 -d campus < /opt/campus/roles.sql
runuser -u postgres -p -- psql -X -v ON_ERROR_STOP=1 -d campus <<'SQL'
\getenv admin_pw ADMIN_PASSWORD
\getenv rw_pw APP_RW_PASSWORD
\getenv ro_pw APP_RO_PASSWORD
\getenv repl_pw REPLICATION_PASSWORD
SELECT 'CREATE ROLE replication LOGIN REPLICATION'
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'replication')
\gexec
SELECT 'CREATE ROLE postgres_exporter LOGIN'
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'postgres_exporter')
\gexec
GRANT CONNECT ON DATABASE campus TO postgres_exporter;
GRANT pg_monitor TO postgres_exporter;
ALTER ROLE admin PASSWORD :'admin_pw';
ALTER ROLE app_rw PASSWORD :'rw_pw';
ALTER ROLE app_ro PASSWORD :'ro_pw';
ALTER ROLE replication PASSWORD :'repl_pw';
SQL
unset ADMIN_PASSWORD APP_RW_PASSWORD APP_RO_PASSWORD REPLICATION_PASSWORD

chgrp postgres /opt/campus /opt/campus/backup.sh
chmod 0750 /opt/campus /opt/campus/backup.sh
cat > /etc/systemd/system/campus-backup.service <<'UNIT'
[Unit]
Description=Upload a logical PostgreSQL backup to S3
Requires=postgresql.service
After=postgresql.service

[Service]
Type=oneshot
User=postgres
UMask=0077
PrivateTmp=true
Environment=PGHOST=/var/run/postgresql
EnvironmentFile=/opt/campus/operations.env
ExecStart=/opt/campus/backup.sh
UNIT

cat > /etc/systemd/system/campus-backup.timer <<UNIT
[Unit]
Description=Run PostgreSQL backups every $BACKUP_INTERVAL_HOURS hours

[Timer]
OnCalendar=*-*-* 00/$BACKUP_INTERVAL_HOURS:00:00 UTC
Persistent=true
AccuracySec=1min
RandomizedDelaySec=0

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now campus-backup.timer
systemctl start campus-backup.service
