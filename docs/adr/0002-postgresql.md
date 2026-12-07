# 0002. PostgreSQL streaming replication on EC2

## Context
The coursework requires self-hosted PostgreSQL. The variant sets RPO to 4 hours and RTO to 1 hour. The application uses a single write endpoint.

## Decision
Use PostgreSQL 17 on two private EC2 instances in separate zones. Use encrypted gp3 data volumes, asynchronous TLS streaming replication, and S3 logical dumps plus EBS snapshots every two hours. Stop the old primary before promotion and repoint the application to the new primary.

## Alternatives considered
Synchronous replication would reduce the exposure to unreplicated acknowledged writes but couples write availability and latency to the standby. Managed RDS Multi-AZ would automate much of this lifecycle and is outside the assigned self-hosted design.

## Consequences
The operator owns patching, WAL, backup integrity and promotion. The failover drill restored application read/write in 63 seconds and preserved three control records. A separate S3 restore took 6 seconds with count and fingerprint verified. These measures describe a small test dataset and the observed replication state.

[Database module](../../terraform/modules/database/main.tf) · [Failover](../evidence/steps-48-53/50-failover-timeline.json) · [Restore](../evidence/steps-48-53/51-restore-result.json)
