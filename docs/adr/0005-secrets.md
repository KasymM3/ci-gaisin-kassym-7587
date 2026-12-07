# 0005. SSM Parameter Store and instance roles

## Context
The database uses distinct passwords for four roles. The app needs a signing key, and workers need a k3s join token. Credentials must work on private EC2 and during deployment.

## Decision
Store six Standard SecureString values in the project namespace. Scope reads to each identity's needs. Use EC2 instance profiles and GitHub OIDC credentials. During deploy, materialize the two app values in a Kubernetes Secret and stage 0400 files owned by UID 10001.

## Alternatives considered
Secrets Manager has managed rotation features but adds recurring secret charges. Static keys inside images, user data or GitHub Secrets would extend exposure and complicate rotation.

## Consequences
The operator owns rotation. Rotate application DB access by granting a replacement login equivalent DML privileges, preparing a new secret version, rolling out, checking readiness and then revoking the old login. Terraform state contains sensitive material even though deployment outputs expose references and the public TLS certificate.

[IAM module](../../terraform/modules/iam/main.tf) · [Deployment script](../../scripts/deploy.sh) · [File permission evidence](../evidence/steps-24-33/25-kubernetes-workload.txt)
