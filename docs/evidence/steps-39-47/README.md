# Шаги 39–47 · Podcast episodes

Проверки выполнены 6 декабря 2026 года на стенде `ci-gaisin-kassym-7587` в `us-east-1`. Команды и скриншоты используют UTC или время UTC+05:00, в зависимости от источника.

| Шаг | Результат | Доказательства |
| --- | --- | --- |
| 39 | Prometheus, Grafana и kube-state-metrics запущены в k3s. Prometheus опрашивает приложение и оба PostgreSQL exporters. Grafana доступна через приватный SSM-туннель. | [Grafana](39-grafana-live.jpg), [проверка сервисов](39-live-telemetry.txt), [временные ряды](39-monitoring-series.txt), [графики PostgreSQL](39-grafana-database.jpg) |
| 40 | CloudWatch Dashboard показывает трафик, 5xx, p95, CPU EC2, RAM и диск БД, подключения и задержку репликации. | [скриншот №32](32-cloudwatch-dashboard.jpg), [конфигурация](40-cloudwatch-dashboard.json) |
| 41 | Семь алертов проекта. CPU строго выше 70%, суммарные 5xx ALB и targets строго выше 20 за минуту. SNS-подписка подтверждена. Во время нагрузочного теста CloudWatch зарегистрировал переход 5xx `OK → ALARM → OK` и успешно опубликовал уведомления в SNS. | [скриншот №33](33-cloudwatch-alarms.jpg), [порог CPU](33-cloudwatch-cpu-threshold.jpg), [SNS](34-sns-confirmed.txt), [правила](41-cloudwatch-alarms.json), [история](41-http-5xx-history.json), [действия SNS](41-http-5xx-notifications.json) |
| 42 | Fluent Bit отправляет JSON-логи приложения, а CloudWatch Agent отправляет логи обеих PostgreSQL EC2. Хранение 7 дней. Запрос с заданным `request_id` найден с HTTP 200. | [скриншот №35](35-logs-insights.jpg), [результат запроса](35-42-request-logs-insights.json), [стримы PostgreSQL](42-postgresql-log-streams.json) |
| 43 | Обе БД без публичного IP. TCP/5432 недоступен снаружи и с временной EC2 в той же VPC с отдельной группой безопасности. Разрешённый worker подключился. Тестовая EC2 и её группа удалены. | [проверки TCP](43-db-isolation.txt) |
| 44 | API и PostgreSQL отклонили 15 символов и приняли 16 без спецсимвола. Временная роль откатилась. 14 тестов прошли. | [HTTP API](44-password-api.txt), [PostgreSQL](44-password-postgresql.txt), [pytest](44-pytest.txt) |
| 45 | Тестовое аудио загрузилось в S3 с SSE-S3. Одна и та же подписанная ссылка вернула 200 до истечения 300 секунд и 403 после. Тестовая запись и версия объекта удалены. | [S3 и срок ссылки](45-s3-presigned.txt) |
| 46 | k6 при 60 запросах/с выполнил 7 201 запроса без ошибок и пропусков. При пике с целью 360 запросов/с выполнено 150 756 запросов, доля ошибок 0,40%, p95 3,79 с. Генератор пропустил 22 044 запланированные итерации. HPA поднялся с 2 до 6 и вернулся на 2. ASG автоматически масштабировалась с 2 до 3 и обратно до 2. | [60 запросов/с](46-steady-k6-60rps.txt), [пиковый прогон](46-steady-k6.txt), [события HPA](46-hpa-events.txt), [хронология ASG](46-asg-timeline.tsv), [скриншот ASG Activity](46-asg-scaling-activity.jpg), [состояние после тестов](46-47-final-kubernetes.txt) |
| 47 | Первый под заменён за 21 с, 163 запроса вернули 200 и один завершился тайм-аутом. Повтор при двух готовых репликах — замена за 14 с, все 43 запроса вернули 200. | [первый прогон](47-pod-replacement.txt), [повтор](47-repeat-replacement.txt), [HTTP-замеры повтора](47-repeat-http-probes.tsv) |

Для проверки изоляции временная EC2 использовала приватную подсеть с NAT для доступа к SSM. Группа безопасности отличалась от группы рабочих узлов, поэтому проверка подтвердила действие ограничения PostgreSQL на уровне групп, включая случай с источником в разрешённом диапазоне Network ACL.

Сохранённые графики Grafana показывают данные после запуска Prometheus. Prometheus хранит данные на диске пода. Графики и выгрузка сохраняют результаты при пересоздании пода. Графики CloudWatch охватывают весь нагрузочный прогон. Тестовые записи из нагрузки и вложение удалены.

После автоматического scale-in из k3s удалена запись уже завершённого узла. Kubernetes восстановил две готовые реплики приложения, мониторинг работает на оставшихся EC2. Проверка /readyz вернула HTTP 200.

The [public-subnet Reachability Analyzer results](43-public-subnet-reachability.json) record both public ALB ENIs blocked from PostgreSQL TCP 5432. The private worker ENI is the reachable control. AWS analyzed the deployed configuration without sending TCP packets.
