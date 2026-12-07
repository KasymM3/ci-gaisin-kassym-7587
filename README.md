# Podcast episodes on AWS

CSS4005 final project by Gaisin Kassym Salamatovich. The FastAPI application manages podcast episodes and attachments. The AWS deployment serves the API over HTTPS, runs k3s on autoscaled ARM64 EC2 workers and stores episode records in self-managed PostgreSQL.

## Architecture

![AWS deployment spanning two availability zones](docs/architecture.png)

The public ALB sends HTTPS traffic to Traefik on k3s workers in private subnets. PostgreSQL runs in dedicated private subnets with TLS streaming replication across two zones. The app stores attachments in a private S3 bucket and returns short-lived download URLs. S3 also holds logical backups, and Amazon Data Lifecycle Manager snapshots encrypted EBS data volumes.

| Layer | Technology |
| --- | --- |
| Application | FastAPI, SQLAlchemy, PostgreSQL, S3 |
| Infrastructure | Terraform, AWS VPC, ALB, EC2 Auto Scaling, EBS |
| Orchestration and release | k3s, Traefik, Kubernetes HPA, GitHub Actions, OIDC, ECR, SSM |
| Monitoring and logs | Prometheus, Grafana, CloudWatch, Fluent Bit, SNS |

See the [architecture decisions](docs/adr/) and [variant settings](terraform/terraform.tfvars).

## Run locally

Start the app and PostgreSQL with Docker Compose. Set a local app key of at least 32 characters and a local database password in the copied environment file.

```bash
cp .env.example .env
docker compose up --build
curl --fail http://localhost:8000/readyz
```

Use [the interactive API docs](http://localhost:8000/docs) to create an episode, upload an attachment and download it. The `monitoring` Compose profile adds local Prometheus and Grafana.

## Deploy to AWS

Use AWS credentials for the target account, Terraform 1.10 or later, the repository's pinned providers and AWS CLI. Set `TF_VAR_notification_email` in your shell to receive the three AWS Budgets alerts by email and subscribe to CloudWatch alarm notifications via SNS. Keep credentials, `.env`, state and plans out of Git.

```bash
umask 077
install -d -m 0700 terraform/.terraform/state
terraform -chdir=terraform init -lockfile=readonly
terraform -chdir=terraform fmt -check -recursive
terraform -chdir=terraform validate
terraform -chdir=terraform plan -out=.terraform/state/deploy.tfplan
terraform -chdir=terraform apply .terraform/state/deploy.tfplan
```

For an existing deployment, use its original state. If the budget already exists outside the state, import it before applying a plan that includes it. Set the same notification email as the existing budget.

```bash
account_id=$(aws sts get-caller-identity --query Account --output text)
terraform -chdir=terraform import module.monitoring.aws_budgets_budget.monthly \
  "${account_id}:ci-gaisin-kassym-7587-budget"
```

Configure the GitHub Actions variables from the deployment outputs. For a different repository, update the Terraform OIDC subject to match that repository.

| Repository variable | Source |
| --- | --- |
| `AWS_REGION`, `RESOURCE_PREFIX`, `K8S_DEPLOYMENT` | `us-east-1`, `ci-gaisin-kassym-7587`, `podcast-app` |
| `AWS_ROLE_ARN` | `terraform -chdir=terraform output -raw github_deploy_role_arn` |
| `ECR_REPOSITORY` | Repository name after the first slash in the `image_repository` output |
| `K3S_SERVER_INSTANCE_ID` | `terraform -chdir=terraform output -raw k3s_server_instance_id` |
| `KUBERNETES_SETTINGS` | `terraform -chdir=terraform output -json kubernetes_settings` |
| `APP_URL` | `terraform -chdir=terraform output -raw app_url` |
| `ALB_CERTIFICATE_PEM` | `terraform -chdir=terraform output -raw alb_certificate_pem` |

A merge to protected `main` triggers the ARM64 build, image scan, ECR publish and SSM deployment. The release pins an image digest and verifies the app through HTTPS. For a manual check, use the public certificate from the current Terraform output:

```bash
terraform -chdir=terraform output -raw alb_certificate_pem > /tmp/podcast-alb.crt
app_url=$(terraform -chdir=terraform output -raw app_url)
curl --fail --cacert /tmp/podcast-alb.crt "$app_url/readyz"
curl --fail --cacert /tmp/podcast-alb.crt "$app_url/info"
```

## Tests and drill results

```bash
make venv
make test
make lint
terraform -chdir=terraform test -filter=tests/database-passwords.tftest.hcl
```

CI checks the API password boundary at 15 and 16 characters. The Terraform test uses the real Random provider to generate credentials and mocks AWS. It checks length and character rules without provisioning cloud resources.

| Test | Observed result |
| --- | --- |
| Steady load at 60 requests/s | 7,201 completed, zero failed, p95 of 495 ms |
| Planned worker-zone drain | 184 of 184 requests returned HTTP 200 |
| Abrupt worker termination | ASG replaced the worker. The partial sample saw 9 HTTP 200, 4 HTTP 502 and 3 network errors. |
| Rolling update and rollback drill | 43 of 43 and 42 of 42 requests returned HTTP 200, respectively |
| PostgreSQL primary failure | Reads and writes recovered in 63 s, with all three control records present |
| S3 logical restore | Restored four rows and matched the source fingerprint in 6 s |

The [project report](REPORT.md), [AWS cost calculation](docs/cost/COST.md) and [demo video](output/DEMO.mp4) accompany these results. The $25 monthly AWS Budget alerts at 50%, 80% and 100%. The $129.16 estimate models a continuously running month.

## What I learned

The first rolling update returned two HTTP 502 responses while endpoints were being removed. Adding a 10-second `preStop` delay gave endpoint changes time to propagate. Separate update and rollback probes showed successful requests throughout those samples. The abrupt EC2 test showed that an ASG can replace a worker even when client requests fail during detection. Testing both cases helped me identify where to tune the ALB health checks and which claims each drill supports.
