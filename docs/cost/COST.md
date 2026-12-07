# AWS cost estimate for Podcast episodes

## 54. Run the platform for 730 hours

Region us-east-1, USD, On-Demand, before credits or taxes. The AWS Billing and Cost Management Pricing Calculator saved the workload on 7 December 2026 as **CSS4005-Podcast-episodes-730h-us-east-1**, ID **a39fcfa8-9ab2-43c2-a3ef-94597705dec7**, status **VALID**. Open Pricing Calculator → Workload estimates in the billing account to view it. The reviewed AWS API result is $126.1569. One CloudWatch dashboard adds $3.00 at list price. The API declined the dashboard usage code, so the modeled month totals **$129.1569 ≈ $129.16**.

| Line | Monthly quantity and rate | USD |
| --- | --- | ---: |
| k3s EC2, t4g.small | 3 × 730 h × $0.0168 | 36.7920 |
| PostgreSQL EC2, t4g.micro | 2 × 730 h × $0.0084 | 12.2640 |
| EBS gp3 | 3 × 12 GiB + 4 × 10 GiB = 76 × $0.08 | 6.0800 |
| Incremental EBS snapshots | 5 GB-month × $0.05 | 0.2500 |
| NAT gateway | 730 h × $0.045 | 32.8500 |
| NAT data processing | 10 GB × $0.045 | 0.4500 |
| Public IPv4 | 3 × 730 h × $0.005, one for NAT and two baseline ALB addresses | 10.9500 |
| Application Load Balancer | 730 h × $0.0225 | 16.4250 |
| ALB LCU | 730 h × 0.25 LCU/h × $0.008 | 1.4600 |
| S3 Standard | 1 GB-month × $0.023 | 0.0230 |
| S3 write and list operations | 1,000 × $0.000005 | 0.0050 |
| S3 read operations | 1,000 × $0.0000004 | 0.0004 |
| ECR image storage | 1 GB-month × $0.10 | 0.1000 |
| CloudWatch metrics | 24 billable month-equivalents × $0.30 | 7.2000 |
| CloudWatch alarm metrics | 8 month-equivalents × $0.10 | 0.8000 |
| CloudWatch Logs ingestion | 1 GB × $0.50 | 0.5000 |
| CloudWatch Logs storage | 0.25 GB-month × $0.03 | 0.0075 |
| **Saved AWS workload subtotal** | 17 lines accepted by the calculator | **126.1569** |
| CloudWatch dashboard | 1 × $3.00 per month | 3.0000 |
| **Total modeled monthly cost** | 730 hours, baseline capacity | **129.1569** |

Five instances, seven encrypted gp3 volumes, two ALB subnets, one NAT and a minimum two-worker ASG come from the deployed inventory and launch templates. ALB LCU, public ALB address count, snapshot bytes, log volume, custom metric count, storage and requests are modeling assumptions. Privately addressed EC2 does not consume public IPv4 by itself. Scale-out above two workers, cross-AZ or outbound transfers, CPU surplus charges, SNS delivery, logs queries and taxes vary with use and are excluded from this baseline. Free tiers and credits can offset some or all actual charges. Standard SSM parameters and the imported certificate contribute no incremental monthly line in the model.

[In-console Pricing Calculator](https://docs.aws.amazon.com/cost-management/latest/userguide/pricing-calculator.html) · [AWS Price List](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/price-changes.html) · [EBS](https://aws.amazon.com/ebs/pricing/) · [VPC](https://aws.amazon.com/vpc/pricing/) · [ALB](https://aws.amazon.com/elasticloadbalancing/pricing/) · [S3](https://aws.amazon.com/s3/pricing/) · [ECR](https://aws.amazon.com/ecr/pricing/) · [CloudWatch](https://aws.amazon.com/cloudwatch/pricing/)

## Cost Explorer and budget alert

Cost Explorer, UnblendedCost, UTC 3 December inclusive through 7 December exclusive. Exported on 7 December 2026. AWS flags all rows as estimated. A Project tag query supplied only an empty value for this window, so account-wide figures are the available actuals.

| UTC day | Usage USD | Credits USD |
| --- | ---: | ---: |
| 3 Dec | 0.0463 | -0.0463 |
| 4 Dec | 0.1844 | -0.1844 |
| 5 Dec | 1.2247 | -1.2247 |
| 6 Dec | 1.5612 | -1.5612 |
| **Total, rounded to cents** | **3.02** | **-3.02** |

Net cost rounds to $0.00. The report keeps month-long workload cost and credit-covered account usage in their original scopes. AWS may add late usage within the period. See [Cost Explorer API](https://docs.aws.amazon.com/cli/latest/reference/ce/get-cost-and-usage.html).

The [refreshed Cost Explorer export](cost-explorer-07-dec-refresh.json) covers 1–7 December UTC, with 7 December partial. The account showed **$4.04 usage before credits**, **−$4.04 credits** and **$0.00 net**, rounded to cents. This seven-day view covers the project period available at export. Estimates can change as AWS posts additional usage.

AWS Budgets returned **ci-gaisin-kassym-7587-budget** as monthly USD 25, with actual-cost alerts at 50%, 80% and 100%, all OK. Terraform now declares that name and those thresholds. The existing budget was imported into the project state. The budget sends notifications when spending crosses a threshold.

The compute, NAT, ALB and public addresses alone model $109.281 per 730 h, about $0.15 per hour before storage or variable usage. One NAT saves $36.50/month in fixed gateway and address charges compared with two. Using k3s avoids a separate managed control-plane service, ASG scale-in returns to two agents, and expiry policies constrain backups, logs and ECR storage. Short deployment windows and final deletion prevent continuous hourly charges.
