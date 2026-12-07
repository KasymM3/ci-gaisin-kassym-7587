# 0001. One NAT gateway for two availability zones

## Context
The variant specifies 10.244.0.0/16 and a $25 monthly budget alert. Private k3s and PostgreSQL hosts need outbound access to AWS API endpoints, package repositories and image layers. The application spans two zones.

## Decision
Put a public subnet, a private application subnet and a private database subnet in each zone. Route private IPv4 egress through one NAT gateway in public-a. Use Security Groups and a database NACL to limit east-west traffic.

## Alternatives considered
A NAT gateway in each zone removes the shared egress dependency. A collection of interface VPC endpoints reduces public egress for supported services, while package installation still needs an outbound path. Public IPs on instances would expose more network surface and add address charges.

## Consequences
One gateway saves approximately $32.85 in gateway-hours plus one $3.65 public IPv4 address per 730-hour month at December 2026 rates. Traffic from us-east-1b can incur cross-AZ transfer. Loss of us-east-1a can interrupt outbound access. The worker-zone drill in us-east-1b does not exercise that failure.

[Network module](../../terraform/modules/network/main.tf) · [Drill evidence](../evidence/steps-48-53/summary.txt)
