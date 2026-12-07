# AWS ECR, k3s и HTTPS · шаги 24–33

Проверки выполнены 6 декабря 2026 года в `us-east-1`. Узлы k3s используют Amazon Linux 2023 ARM64 и `t4g.small`. Образ собран из снимка локального Git-дерева с SHA `a4f8164292b49363d4ebce64a19cbf3194b1f578`. Trivy завершился с кодом 0 при проверке уровня CRITICAL до публикации в ECR.

| Снимок | Что подтверждает | Текстовый результат |
| --- | --- | --- |
| [№21 · ECR](21-ecr-image.jpg) | ARM64-образ опубликован с неизменяемым SHA-тегом. Включено сканирование при публикации. | [ECR и lifecycle](21-ecr.txt), [Trivy](21-trivy.txt) |
| [№22 · ASG](22-asg-capacity.jpg), [№23 · CPU policy](23-asg-cpu-policy.jpg) | Min/desired/max — 2/2/4. Target Tracking сохраняет настроенную цель ASG 60% средней загрузки CPU рабочих EC2. | [ASG и EC2](22-asg.txt), [Политика](23-asg-cpu-policy.txt) |
| [№24 · Узлы k3s](24-k3s-nodes.jpg) | Control plane и оба worker в статусе Ready. Рабочие узлы в `us-east-1a` и `us-east-1b`. Traefik использует NodePort 30080. Шифрование Kubernetes Secrets включено. | [Узлы, Traefik и шифрование](24-k3s-nodes.txt) |
| [№25 · Deployment](25-kubernetes-workload.jpg), [№26 · HPA](26-kubernetes-hpa.jpg) | Два готовых пода в разных зонах. HPA получил метрики и показал 6% при целевых 60% CPU, диапазон 2–6 подов. Файлы секретов принадлежат UID 10001 и имеют права `0400`. | [Rollout](25-30-rollout.txt), [Deployment](25-kubernetes-workload.txt), [HPA и метрики](26-kubernetes-hpa.txt) |
| [№27 · Слушатели ALB](27-alb-https-listeners.jpg), [№28 · Healthy targets](28-healthy-targets.jpg) | HTTP:80 отвечает редиректом 301 на HTTPS:443. Две цели Healthy на порту 30080. | [ALB, слушатели и цели](27-28-alb.txt), [ACM](32-acm.txt) |
| [№29 · Проверка HTTPS в SSM](29-https-app.jpg) | `/readyz` и `/info` вернули HTTP 200 при проверке сертификата. `/readyz` подтвердил PostgreSQL и S3. | [Проверка с рабочей станции](29-https-app.txt), [Та же проверка с k3s server](29-https-ssm.txt) |

В DB NACL добавлены ответы на порты 1024–32767 только в две подсети k3s. Flannel может использовать эти порты при маскарадинге подключений подов. Security Group БД и ограничение входящего PostgreSQL на 5432 сохранены.

[Открыть Podcast episodes](https://ci-gaisin-kassym-7587-alb-2138921176.us-east-1.elb.amazonaws.com). Для проверки из терминала укажи `curl --cacert 32-alb-public-certificate.crt` при запуске из этого каталога. [Публичный сертификат ALB](32-alb-public-certificate.crt)

