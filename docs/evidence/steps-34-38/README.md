# CSS4005. Шаги 34–38

- [PR №1](https://github.com/KasymM3/ci-gaisin-kassym-7587/pull/1) добавляет CI/CD и содержит историю демонстрации блокировки.
- [Неуспешный запуск](https://github.com/KasymM3/ci-gaisin-kassym-7587/actions/runs/47668817838) показал, что намеренно неверный тест провалился. В тот же момент GitHub вернул для PR состояние `BLOCKED`. Аудит также обнаружил проблему в Pytest 8.3.5.
- [Исправленный запуск PR](https://github.com/KasymM3/ci-gaisin-kassym-7587/actions/runs/47668964096) прошёл после удаления демонстрационного теста и обновления до Pytest 9.0.3.
- [Запуск на main после слияния](https://github.com/KasymM3/ci-gaisin-kassym-7587/actions/runs/47669069127) выполняет публикацию в ECR и деплой в k3s через SSM.
- [Активное правило main](https://github.com/KasymM3/ci-gaisin-kassym-7587/rulesets/28874370) требует PR и три проверки GitHub Actions, запрещает force push и удаление ветки.

Trivy блокирует выпуск при находках уровня **CRITICAL** в образе. Сканирование Terraform показывает замечания в логе. Две находки **CRITICAL** относятся к выходу на TCP 443 через NAT для групп приложения и базы, у которых исходящий адрес может быть любым. Откат при неуспешной HTTPS-проверке протестирован локально с имитацией Kubernetes и ALB. Тест вернул ошибку и вызвал восстановление старых ConfigMap и ревизии Deployment.

## Обновление k3s

[PR №2](https://github.com/KasymM3/ci-gaisin-kassym-7587/pull/2) добавил паузу preStop в 10 секунд. [Финальный автодеплой](https://github.com/KasymM3/ci-gaisin-kassym-7587/actions/runs/47669486815) опубликовал и развернул коммит `2dafeb78361f`. При обновлении старых подов без preStop зафиксировано 129 ответов HTTP 200 и два HTTP 502. При проверочном rolling restart подов с preStop получено 36 ответов HTTP 200 из 36. Итоговое состояние Deployment — две готовые реплики.
