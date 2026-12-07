# CSS4005 Final Project Report

## 0. Cover

**Podcast episodes on AWS**

| Item | Detail |
| --- | --- |
| Student | Gaisin Kassym Salamatovich |
| Student ID | s23068285 |
| Course / stream | CSS4005-ENG-2 · Cloud Infrastructure Construction |
| Track | AWS, own account |
| Region / zones | us-east-1 · us-east-1a and us-east-1b |
| Repository | [KasymM3/ci-gaisin-kassym-7587](https://github.com/KasymM3/ci-gaisin-kassym-7587) |
| Demo video | DEMO.mp4 in the submission package |
| Date | 7 December 2026 |
| Tested release | 2dafeb78361f |

The application manages podcast episodes and their attachments. The platform serves the app over HTTPS, deploys reviewed changes through GitHub Actions and operates PostgreSQL on two private EC2 instances.

**Observed during drills:** 63 s to recover application read/write after primary failure, 6 s to restore the logical backup and 184 successful probes during a controlled worker-zone outage.

<!-- page -->

## 1. Variant applied

| Field | My value | Where it is applied or verified |
| --- | --- | --- |
| theme | Podcast episodes | [ConfigMap](k8s/configmap.yaml), /info |
| resource_prefix | ci-gaisin-kassym-7587 | [Provider and tags](terraform/main.tf), ALB and AWS evidence |
| vpc_cidr | 10.244.0.0/16 | [Network module](terraform/modules/network/main.tf), §3 |
| traffic_pattern | steady | [k6 test](tests/load.js), [ASG policy](terraform/modules/cluster/main.tf), §5 |
| rpo | 4 h | [Backup script](scripts/db-primary.sh), [DLM](terraform/modules/storage/main.tf), §7 |
| rto | 1 h | Failover 63 s and restore 6 s, §7 |
| monthly_budget_usd | $25 | AWS Budgets alert, §13 |
| db_engine | PostgreSQL | [Database module](terraform/modules/database/main.tf), streaming evidence, §7 |
| clickhouse_required | no | [Deployment settings](terraform/outputs.tf), analytics false in /info |
| cluster | k3s-on-autoscaled-vms | [Launch templates and ASG](terraform/modules/cluster/main.tf), §4 |
| hpa_cpu_target | 60% | [HPA manifest](k8s/hpa.yaml), §5 |
| password_min_length | 16 | [credcheck](scripts/db-common.sh), [tests](tests/test_app.py), §7 |
| password_require_symbol | no | [credcheck](scripts/db-common.sh), [tests](tests/test_app.py), §7 |
| alert_cpu_pct | 70% | [CloudWatch alarms](terraform/modules/monitoring/main.tf), §12 |
| alert_5xx_per_min | 20 | [Combined ALB/target alarm](terraform/modules/monitoring/telemetry.tf), §12 |
| backup_retention_days | 30 | [S3 and DLM policies](terraform/modules/storage/main.tf), §6 |

All 16 assigned fields are set in [terraform.tfvars](terraform/terraform.tfvars). The deployment region is recorded separately on the cover.

<!-- page -->

## 2. Architecture

### 2.1 Diagram

![Figure 1. Deployed topology for ci-gaisin-kassym-7587.](docs/architecture.png)

The HTTPS listener forwards to Traefik NodePort 30080 on registered ASG workers. Traefik routes to the Kubernetes Service and pod port 8000. The application uses PostgreSQL over TLS and stores attachments in a private S3 bucket. GitHub Actions publishes to ECR and sends an SSM command to the private k3s server.

### 2.2 Shared responsibility

AWS operates the underlying physical infrastructure and the managed service layers for ALB, EBS, S3, IAM, SNS and SSM. The project operator owns VPC routes, security rules, data permissions, secrets, Linux updates, k3s and application deployment. With self-hosted PostgreSQL, the operator also installs patches, monitors WAL, coordinates promotion and tests recovery.

### 2.3 Architecture Decision Records (≥ 4)

| Decision | Engineering trade-off |
| --- | --- |
| [0001 Single NAT](docs/adr/0001-network.md) | Saves fixed hourly charges. A shared egress path creates a dependency on us-east-1a. |
| [0002 PostgreSQL on EC2](docs/adr/0002-postgresql.md) | Streaming and two backup paths meet the lab design. Failover and patching need an operator. |
| [0003 k3s and ASG](docs/adr/0003-k3s.md) | Pod and VM scaling react independently. A single server owns the control plane. |
| [0004 ALB TLS](docs/adr/0004-tls.md) | Encrypts the public path. The AWS hostname uses a private trust anchor. |
| [0005 SSM secrets](docs/adr/0005-secrets.md) | Scoped, encrypted Standard parameters. The operator owns rotation and state protection. |

<!-- page -->

## 3. Networking

| Tier | us-east-1a | us-east-1b | Default route |
| --- | --- | --- | --- |
| Public | 10.244.1.0/24 | 10.244.2.0/24 | Internet Gateway |
| Application | 10.244.11.0/24 | 10.244.12.0/24 | NAT Gateway in public-a |
| Database | 10.244.21.0/24 | 10.244.22.0/24 | NAT Gateway in public-a |

| Security Group flow | Port / protocol | Why it is required |
| --- | --- | --- |
| Internet to ALB | TCP 80, 443 | HTTP redirect and public HTTPS |
| ALB group to app group | TCP 30080 | Traefik NodePort and /readyz health checks |
| App group to k3s server group | TCP 6443 | Kubernetes API and worker join |
| App group to app group | UDP 8472, TCP 10250 | Flannel overlay and kubelet |
| App group to DB group | TCP 5432, 9187 | PostgreSQL access and exporter scraping |
| DB group to DB group | TCP 5432 | Replication and controlled failover |
| App and DB groups to IPv4 destinations | TCP 443 outbound | AWS APIs, SSM, package and image access |

The stateless database NACL adds subnet-level restrictions for database, exporter, replication and return traffic. It permits response ports required by pod traffic after source NAT. The Security Groups additionally require an allowed source identity. EC2 hosts have no public SSH ingress.

**Isolation proof.** TCP probes from the workstation and an EC2 in a private app subnet with a separate security group failed. A k3s worker connected. On 7 December, AWS VPC Reachability Analyzer modeled TCP 5432 to 10.244.21.10 from the ALB interfaces in both public subnets. Both paths were blocked by security group and subnet ACL rules. The private worker path was reachable. This public-subnet evidence is a configuration analysis. A live TCP probe from a public EC2 remains untested. [TCP probes](docs/evidence/steps-39-47/43-db-isolation.txt) · [Public-subnet analyses](docs/evidence/steps-39-47/43-public-subnet-reachability.json)

## 4. Compute, Linux and the Kubernetes cluster

Amazon Linux 2023 ARM64 starts via separate launch templates for the server, workers and DB roles. k3s v1.34.11+k3s1 runs on three baseline t4g.small hosts. The server and one worker sit in us-east-1a, with another worker in us-east-1b. Private EC2 instances require IMDSv2. SSM provides shell access and commands. PostgreSQL runs as postgres and the app runs as UID 10001. PostgreSQL is installed from the platform packages. Ongoing OS patching is an operator task. [EC2 and listening-port proof](docs/evidence/steps-19-23/17-primary.txt) · [k3s nodes](docs/evidence/steps-24-33/24-k3s-nodes.txt)

The podcast-app Deployment starts two replicas, requests 100m CPU and 128 MiB RAM, caps them at 500m and 256 MiB, and uses /healthz and /readyz probes. Zone topology spreading places replicas across workers. A ConfigMap stores settings. An init container stages SSM-backed Secret files into a memory-backed volume for the non-root app. A 10-second preStop delay lets endpoints drain during rollout. [Deployment](k8s/deployment.yaml) · [Live workload](docs/evidence/steps-24-33/25-kubernetes-workload.txt)

<!-- page -->

## 5. Load balancing and auto scaling

ALB has two public subnets and redirects port 80 to 443. Its instance target group sends traffic to port 30080 and checks /readyz. To shorten failure detection, the live ALB and Terraform now use a 10-second interval and two consecutive failures, down from 30 seconds and three failures. Both workers remained healthy. All 12 post-change HTTPS readiness probes returned 200. The earlier abrupt-termination results below precede this tuning. [ALB configuration and probes](docs/evidence/steps-48-53/48-alb-health-check-update.txt) · [HTTPS certificate evidence](docs/evidence/steps-24-33/29-https-app.txt)

| Test | Outcome |
| --- | --- |
| Steady k6, target 60 req/s | 7,201 completed, zero failures or dropped iterations, p95 495 ms |
| Higher ramp, target peak 360 req/s | 150,756 completed, 0.40% failed, p95 3.79 s, 22,044 dropped iterations |
| Pod deletion | Replacement after 21 s with one timeout. Repeat after 14 s with 43/43 HTTP 200. |
| Abrupt worker termination | ASG replaced the EC2, which joined k3s and became Healthy. Partial sample captured 9 HTTP 200, 4 HTTP 502 and 3 network errors. |

AWS target tracking uses average worker CPU (60%, min/desired/max 2/2/4). HPA uses app CPU relative to requested CPU (60%, range 2–6). HPA reached six pods and ASG reached three workers. Both returned to two. The peak target describes the planned arrival rate. Dropped iterations show the load generator did not reach it throughout the window.

![Figure 2. Observed test latency, pod counts and ASG desired capacity.](docs/scaling.png)

[Steady output](docs/evidence/steps-39-47/46-steady-k6-60rps.txt) · [Peak output](docs/evidence/steps-39-47/46-steady-k6.txt) · [HPA events](docs/evidence/steps-39-47/46-hpa-events.txt) · [Termination result](docs/evidence/steps-48-53/48-result.json)

<!-- page -->

## 6. Storage

The S3 bucket uses versioning, SSE-S3 encryption, owner-enforced ownership and Block Public Access. Logical backups use the backups/ prefix and a 30-day lifecycle. The attachment test used one link and returned HTTP 200 before its 300-second expiry and HTTP 403 afterwards. Each database host has an encrypted 10 GiB gp3 root volume and a separate encrypted 10 GiB gp3 data volume. DLM snapshots each DB data volume every two hours and retains snapshots for 30 days. [Storage module](terraform/modules/storage/main.tf) · [Presigned URL result](docs/evidence/steps-39-47/45-s3-presigned.txt) · [Snapshots](docs/evidence/steps-19-23/20-ebs-snapshots.txt)

## 7. Self-hosted database

PostgreSQL 17.12 runs on EC2 t4g.micro. Primary 10.244.21.10 sits in us-east-1a and replica 10.244.22.10 in us-east-1b. pg_basebackup seeds the standby, then asynchronous TLS 1.3 streaming follows WAL. One replication observation recorded 0 bytes of lag. The app uses app_rw. admin owns the schema, app_rw has DML access and app_ro can only read. CREATE TABLE for app_rw and INSERT for app_ro both failed as designed. credcheck rejects a 15-character password for CREATE ROLE and ALTER ROLE and accepts 16 alphanumeric characters without a symbol. The API tests now cover 15 characters, 16 without punctuation and 16 with punctuation. CI also generates test credentials with Terraform’s Random provider against mocked AWS resources. [Streaming](docs/evidence/steps-19-23/17-streaming-status.txt) · [Role tests](docs/evidence/steps-19-23/18-roles-and-password.txt)

| Drill | What was verified | Elapsed |
| --- | --- | --- |
| Primary stop and standby promotion | Application read/write recovered. All three control records survived and lag at the checkpoint was 0 bytes. | 63 s vs 1 h RTO |
| S3 logical restore | Restored a separate DB. All four rows and the source fingerprint matched. | 6 s end to end vs 1 h RTO |
| Planned failback | Original primary first rejoined as standby. Writes paused while WAL caught up, then the original topology and backup timer were restored. | 44 s |

Logical backups and disk snapshots run every two hours. This leaves margin within the four-hour RPO if a scheduled backup completes. Replication reduces exposure between backups. The measured failover applies to this checkpoint and does not establish zero loss for all failures. [Failover timeline](docs/evidence/steps-48-53/50-failover-timeline.json) · [Restore result](docs/evidence/steps-48-53/51-restore-result.json)

| Area | Self-hosted PostgreSQL | RDS PostgreSQL Multi-AZ |
| --- | --- | --- |
| Backups | Maintain pg_dump, DLM and restore scripts | Managed automatic backups and point-in-time recovery |
| Patching | Schedule OS and DB maintenance | AWS manages platform maintenance in configured windows |
| Failover | Fence old primary, promote and update app | Service performs failover using the DB endpoint |
| Monitoring | Install and maintain CloudWatch Agent and exporter | Managed metric integration and optional insights |
| Cost and effort | EC2, EBS, snapshots and operator time | Managed instance, storage and Multi-AZ pricing with less operational work |

Self-hosting matches the lab and makes replication and restore mechanics visible. RDS Multi-AZ is appropriate when managed maintenance and failover are worth its pricing and operational constraints.

<!-- page -->

## 8. Identity and secrets

| Identity | Access and purpose |
| --- | --- |
| k3s server | SSM managed node, k3s join token and app secrets used for deployment |
| k3s agent | k3s join token, ECR image pulls and project attachment-prefix access |
| PostgreSQL | Role credentials needed at boot, backup prefix and DB telemetry |
| GitHub deploy | Federates through OIDC for the project main branch. Publishes ECR images and uses SSM on the tagged k3s server. |
| DLM | Manages project database EBS snapshots |

SSM Standard SecureString stores db/admin, db/app-rw, db/app-ro, db/replication, app/secret-key and k3s/token. Roles fetch values at boot or deploy. The app gets 0400 files readable by UID 10001. User data and Terraform outputs use parameter names. Gitleaks scans the Git history. Image construction copies code and dependencies. Terraform protects the private key and generated passwords through local state controls described in §11. [IAM code](terraform/modules/iam/main.tf) · [OIDC trust](terraform/modules/iam/github.tf) · [Deployment script](scripts/deploy.sh)

**Rotation plan.** Create an equivalent login for app_rw privileges, stage new credentials, roll out and verify readiness and writes, then revoke the old login. Keep the old credential available only during the rollback window. Replace the app signing key with a planned rollout and account for any signed tokens affected. Rotation was designed but not exercised in these drills.

## 9. Containers and CI/CD

The Dockerfile runs the app as non-root. GitHub checks run Ruff, pytest, Gitleaks, pip-audit, Terraform format/validate and Trivy. A trusted main run builds the ARM64 image, blocks on CRITICAL image findings, publishes an immutable Git SHA tag to ECR and deploys by image digest through SSM. Untrusted PRs do not receive cloud credentials. The workflow waits for the remote command, verifies readiness via HTTPS and can revert deployment and configuration.

The protected main ruleset requires a PR and checks. It blocks force pushes. An intentionally failing test blocked PR #1, and an audit finding in pytest 8.3.5 was addressed by updating to 9.0.3. The corrected main run shipped the image. During the rollback drill, the previous release SHA a73236360627 reappeared in /info. The update had 43/43 HTTP 200 and rollback 42/42. Earlier rollout evidence captured two HTTP 502 before preStop was added.

![Figure 3. Final successful GitHub Actions release for the project.](docs/evidence/steps-34-38/30-final-successful-run.jpg)

[Blocked run](https://github.com/KasymM3/ci-gaisin-kassym-7587/actions/runs/47668817838) · [Final run](https://github.com/KasymM3/ci-gaisin-kassym-7587/actions/runs/47669486815) · [Ruleset](https://github.com/KasymM3/ci-gaisin-kassym-7587/rulesets/28874370) · [Rollback evidence](docs/evidence/steps-48-53/52-rollback-result.json)

<!-- page -->

## 10. Security checks — findings table

| Check / tool | Observed finding | Severity / disposition |
| --- | --- | --- |
| Gitleaks | Full-history job passed on the successful run | Check gates the build |
| Trivy image / ECR | CRITICAL gate passed. ECR scan on push enabled. | Build blocks CRITICAL |
| Trivy Terraform | AWS-0104 flags HTTPS egress to any IPv4 destination on app and DB groups | CRITICAL. Accepted for documented NAT egress. Public ingress is separately constrained. |
| Trivy Terraform | AWS-0053 flags the public ALB. AWS-0132 flags SSE-S3 without a customer-managed KMS key. | HIGH. Internet-facing ALB and SSE-S3 are deliberate choices. |
| Trivy Terraform | AWS-0131 flags root device encryption in static analysis. AWS-0095 flags SNS encryption. | HIGH. Launch templates and describe-volumes show encrypted gp3. SNS without a topic KMS key remains an open finding. |
| pip-audit | Older pytest had a flagged advisory | Updated before release |
| PostgreSQL, API and CI | API rejects 15 characters and accepts 16 with or without punctuation. The Terraform test checks freshly generated credentials. | 14 application tests and one Terraform test passed locally |
| Network review | TCP probes blocked from untrusted sources and accepted from a worker. Both public ALB paths were blocked in AWS Reachability Analyzer. | TCP probes and AWS configuration analysis |
| Storage review | Private bucket, SSE-S3, encrypted disks, URL expiry | Verified |
| IAM / TLS review | Instance profiles and scoped OIDC. Trusted-certificate HTTPS probe succeeded. | Lab certificate requires trust anchor |

[Trivy evidence](docs/evidence/steps-34-38/35-trivy-terraform-findings.txt) · [CI workflow](.github/workflows/ci.yml) · [API password tests](tests/test_app.py) · [Generated credential test](terraform/tests/database-passwords.tftest.hcl)

## 11. Infrastructure as Code

The Terraform root composes network, security, storage, iam, database, loadbalancer, cluster and monitoring. Kubernetes resources live under k8s/ and deploy/monitoring/. Bootstrap and release scripts live under scripts/. Variant inputs are in terraform.tfvars. terraform fmt -check -recursive and terraform validate are CI checks and passed locally on 7 December.

The local backend uses terraform/.terraform/state/terraform.tfstate in a restricted directory. Git ignores state and plans. Terraform now uses the existing **ci-gaisin-kassym-7587-budget** name with a USD 25 limit and actual-spend alerts at 50%, 80% and 100%. The existing budget was imported into the local state under module.monitoring.aws_budgets_budget.monthly.

The monitoring and load-test changes were merged into public main in [PR #3](https://github.com/KasymM3/ci-gaisin-kassym-7587/pull/3) at 396d37b, with [GitHub Actions passing](https://github.com/KasymM3/ci-gaisin-kassym-7587/actions/runs/47809410250). The timed destroy/apply rebuild (step 55) remains pending.

<!-- page -->

## 12. Monitoring and logging

CloudWatch covers ALB requests, 5xx and p95, worker CPU and DB metrics. Grafana and Prometheus show app request rate, errors and duration, Kubernetes metrics and PostgreSQL metrics. Grafana access uses an SSM tunnel. Fluent Bit ships app JSON logs and CloudWatch Agent ships PostgreSQL logs with seven-day retention. The saved Logs Insights query exposes request_id, and a known request ID returned an HTTP 200 log event.

| Alert | Configured threshold |
| --- | --- |
| Worker CPU | >70% across three one-minute periods |
| Combined ALB and target 5xx | >20 in one minute |
| Unhealthy targets and ALB p95 | At least one unhealthy target, or p95 at least 1 s |
| DB primary and replica disks | >80%, one alarm per host |
| PostgreSQL replication lag | >60 s or missing streaming telemetry |

CloudWatch recorded CPU ALARM at 11:08:18 and OK at 11:10:18 on 7 December (UTC+05:00) and two SNS publications. The SNS email subscription was confirmed. Delivery to an inbox was outside the observed evidence. The 5xx alarm also fired and resolved during load.

![Figure 4. CloudWatch CPU alarm history for ci-gaisin-kassym-7587.](docs/evidence/steps-48-53/53-cloudwatch-alarm-history.jpg)

[Dashboard definition](docs/evidence/steps-39-47/40-cloudwatch-dashboard.json) · [Grafana evidence](docs/evidence/steps-39-47/39-grafana-live.jpg) · [Saved request log](docs/evidence/steps-39-47/35-42-request-logs-insights.json) · [SNS actions](docs/evidence/steps-48-53/53-sns-result.json)

<!-- page -->

## 13. High availability, Well-Architected and cost

The controlled worker-zone drill put the us-east-1b worker in standby, cordoned and drained the node, then stopped it. Both ready pods ran in us-east-1a and all 184 sampled requests returned HTTP 200. After restoration both workers became healthy. This exercise left the NAT, k3s control plane and database working. The one-server control plane and one NAT gateway remain single points of failure. [Zone drill](docs/evidence/steps-48-53/49-zone-http.tsv)

### AWS Well-Architected review

**Operational Excellence.** Protected main and SSM deployment create a trace from reviewed SHA to readiness. The saved CloudWatch query associates a request ID with service logs. The rollout and failback drills record the actions and impact an operator can explain.

**Security.** Private hosts, group-to-group rules, IMDSv2, encrypted SSM parameters and non-root pods reduce exposure. The independent DB TCP probe and server-side password rejection provide behavioural checks. The Trivy table records the remaining trade-offs.

**Reliability.** Two worker zones, ASG replacement, streaming replication, paired backup paths and exercised rollback provide distinct recovery mechanisms. The worker fault produced errors during abrupt termination. Failover met the time target for the observed sample.

**Performance Efficiency.** HPA raises application concurrency while ASG expands worker compute. The 60 req/s run provides a steady baseline. At the higher ramp, dropped iterations and p95 3.79 s identify the tested setup’s capacity limit.

**Cost Optimization.** One NAT gateway reduces fixed egress charges. T4g sizes, a two-worker baseline, scale-in after load and a 30-day retention policy limit usage. A $25 AWS Budget on the live account alerts at 50%, 80% and 100%.

**Sustainability.** Graviton instances and measured scale-in reduce unnecessary running capacity. The two-scale policies returned the platform to its minimum after testing. Seven-day log retention and 30-day backup expiry constrain storage growth. The project collected no energy or emissions measurement.

### Cost and teardown

| Scope | Amount (USD) | Basis |
| --- | --- | --- |
| Workload, 24/7 | $129.16/month | AWS Pricing Calculator $126.16 plus $3.00 for one dashboard at list price, before credits |
| Account usage, 1–7 Dec UTC | $4.04 | Cost Explorer UnblendedCost before credits, estimated. 7 Dec is partial. |
| Account credits, same window | -$4.04 | Cost Explorer Credit grouping |
| Account net, same window | $0.00 | Rounded to cents |

The 730-hour estimate assumes baseline capacity, 0.25 average ALB LCU and small test data volumes. The platform is sized for short deployment and test windows. Cost Explorer shows estimated account-wide usage through the partial 7 December billing day, below the $25 threshold at export. A final total requires the full billing window. Final teardown proof (step 59) remains pending after grading. [Itemized cost calculation](docs/cost/COST.md) · [Refreshed billing evidence](docs/cost/cost-explorer-07-dec-refresh.json)

<!-- page -->

## 14. Reflection

**Hardest problem.** The first application update returned two HTTP 502s while old endpoints were terminating. The release added a ten-second preStop delay to give endpoint propagation time. The later restart returned 36/36 HTTP 200. The rollback drill independently returned 43/43 during update and 42/42 during rollback. Abrupt worker termination still produced errors. These experiments separate workload rollout behaviour from a sudden infrastructure fault.

**Next iteration.** Exercise the complete destroy/apply from a reviewed commit and save elapsed time, readiness and replication evidence. Then evaluate a second NAT and HA control plane against the cost cap. Test a fresh backup while writes continue and compare recovery time on a larger dataset. Use a trusted certificate if a controlled domain becomes available.

**Sources and tools.** Used the CSS4005 final project instructions, report template and rubric, [course starter](https://github.com/weeebdev-edu/css4005-final-project), [AWS Well-Architected](https://aws.amazon.com/architecture/well-architected/), the AWS Pricing Calculator and Cost Explorer, Terraform, AWS CLI, SSM, k3s, PostgreSQL, k6, GitHub Actions, Trivy, CloudWatch and Grafana. Codex assisted with implementation, verification scripts, evidence review, reconciliation and drafting. Test values are from captured runs.

### Evidence index

| Area | Evidence |
| --- | --- |
| Database and backup | [Steps 19–23](docs/evidence/steps-19-23/README.md) |
| Cluster, HPA and HTTPS | [Steps 24–33](docs/evidence/steps-24-33/README.md) |
| CI/CD and ruleset | [Steps 34–38](docs/evidence/steps-34-38/README.md) |
| Observability and load | [Steps 39–47](docs/evidence/steps-39-47/README.md) |
| Failure and recovery | [Steps 48–53](docs/evidence/steps-48-53/summary.txt) |
| Estimate and billing | [Cost calculation](docs/cost/COST.md) |

![Figure 5. Kubernetes HPA evidence for the Podcast episodes deployment.](docs/evidence/steps-24-33/26-kubernetes-hpa.jpg)
