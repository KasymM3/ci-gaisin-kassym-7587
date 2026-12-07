# AWS PostgreSQL · шаги 19–23

Проверки выполнены 6 декабря 2026 года в `us-east-1`. ВМ используют Amazon Linux 2023 ARM64 и `t4g.micro`, как в конфигурации проекта. Текстовые файлы содержат вывод AWS CLI и SSM Run Command. Скриншоты сделаны в AWS Console. Время в выводе SSM указано в UTC.

| Скриншоты | Что подтверждают | Текстовые результаты |
| --- | --- | --- |
| [№15 · EC2](15-ec2.jpg) и [№16 · EBS](16-ebs.jpg) | Primary в `us-east-1a`, replica в `us-east-1b`. Публичных IP нет. На каждой ВМ корневой и отдельный зашифрованный диск gp3 по 10 ГиБ. | [EC2 и EBS](15-16-ec2-ebs.txt), [Launch Templates](15-launch-templates.txt) |
| [№17 · Репликация](17-postgres-streaming.jpg) | Оба сервера используют PostgreSQL 17.12. Потоковая репликация по TLS 1.3 в состоянии `streaming`, отставание в момент проверки — 0 байт. Реплика прочитала тестовую запись после её создания на primary и подтвердила, что после удаления записей с тестовым ID нет. | [Primary](17-primary.txt), [Replica](17-replica.txt), [TLS и fstab](17-tls-and-mount.txt), [Запись на реплике](17-replicated-record.txt), [Реплика после удаления](17-replica-after-cleanup.txt) |
| [№18 · Права ролей](18-roles-and-password.jpg) и [парольная политика](18-password-minimum.jpg) | `app_rw` может записывать и удалять строки. `CREATE TABLE` для `app_rw` и `INSERT` для `app_ro` отклонены. PostgreSQL отклонил `CREATE ROLE` и `ALTER ROLE` с 15 символами и принял пароль из 16 букв и цифр без спецсимволов. Тестовые роли откатились вместе с транзакциями. | [Проверки ролей и паролей](18-roles-and-password.txt) |
| [№19 · Бэкап в S3](19-s3-backup.jpg) | Первый `pg_dump` загружен в S3. Архив скачан и прочитан `pg_restore --list`, в нём есть таблица `items` и запись о её данных. Таймер запускает копирование каждые два часа, срок хранения в S3 — 30 дней. | [S3 и lifecycle](19-s3-backup.txt), [Проверка архива](19-backup-archive.txt), [Таймер и успешная загрузка](17-primary.txt) |
| [№20 · Снимки EBS](20-ebs-snapshots.jpg) и [расписание DLM](20-dlm-schedule.jpg) | DLM автоматически создал два зашифрованных снимка томов данных 6 декабря около 17:37 UTC+5. Оба в статусе `completed`. Политика запускается каждые два часа со сроком хранения 30 дней. | [Политика DLM и два снимка](20-ebs-snapshots.txt) |

CloudWatch Agent и PostgreSQL exporter активны на обеих ВМ. Экспортер вернул `pg_up 1` на обоих узлах, а CloudWatch получил метрики памяти и тома данных. [Метрики CloudWatch](20-cloudwatch-db-metrics.txt)
