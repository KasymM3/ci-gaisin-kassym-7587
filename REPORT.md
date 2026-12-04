# ci-gaisin-kassym-7587 · Podcast episodes

## Этап 3. Подготовка Terraform

| Параметр | Значение | Где применяется |
| --- | --- | --- |
| `region` | `us-east-1` | Провайдер AWS, AWS CLI на виртуальных машинах и приложение |
| `theme` | Podcast episodes | `APP_NAME` в ConfigMap приложения |
| `resource_prefix` | `ci-gaisin-kassym-7587` | Имена ресурсов, тег `Project` и namespace Kubernetes |
| `vpc_cidr` | `10.244.0.0/16` | VPC и шесть подсетей `/24` в двух зонах |
| `traffic_pattern` | `steady` | Target tracking по средней загрузке CPU ASG с прогревом 180 секунд |
| `rpo_hours` | 4 | Расписание снимков EBS и логических копий PostgreSQL |
| `rto_hours` | 1 | Лимит времени в сценариях восстановления и переключения |
| `monthly_budget_usd` | 25 | Месячный бюджет AWS. Для письма нужен `TF_VAR_notification_email` |
| `db_engine` | `postgresql` | Первичная ВМ и потоковая реплика PostgreSQL 17 |
| `clickhouse_required` | `false` | Пустой `CLICKHOUSE_URL` отключает аналитику |
| `cluster` | `k3s-on-autoscaled-vms` | Сервер k3s и ASG на 2–4 рабочих узла |
| `hpa_cpu_target` | 60 | Целевая утилизация CPU HPA в Kubernetes |
| `password_min_length` | 16 | Генерация паролей БД, проверка в скриптах запуска и политика приложения |
| `password_require_symbol` | `false` | Правила генерации и проверки паролей |
| `alert_cpu_pct` | 70 | Алерт CloudWatch по CPU рабочих узлов |
| `alert_5xx_per_min` | 20 | Алерт CloudWatch по ответам HTTP 5xx от целей ALB |
| `backup_retention_days` | 30 | Хранение снимков EBS и срок действия объектов с бэкапами в S3 |

Облачные замеры и результаты учебных проверок можно добавлять в `docs/evidence/` после развёртывания. RPO и RTO в таблице обозначают целевые показатели. Их нужно подтвердить по времени последней восстановимой записи и полному времени недоступности приложения, включая восстановление работы через ALB.
