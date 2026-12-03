# Домашнее задание «Кластеры. Ресурсы под управлением облачных провайдеров»

Схема разделяет данные и приложения: MySQL размещается в приватных подсетях, Kubernetes — в публичных. Для MySQL предусмотрены три хоста в разных зонах, для Kubernetes — региональный мастер и группа узлов с масштабированием от трёх до шести.

## 1. Сеть и MySQL

В [Terraform](terraform/main.tf) используются существующие VPC, public- и private-подсети из 15.1. К ним добавлены ещё две public- и две private-подсети в остальных зонах.

| Зона | Public | Private |
|---|---|---|
| ru-central1-a | Исходная public из 15.1 | Исходная private из 15.1 |
| ru-central1-b | 10.20.2.0/24 | 10.20.12.0/24 |
| ru-central1-d | 10.20.3.0/24 | 10.20.13.0/24 |

Три хоста Managed MySQL привязаны к разным private-подсетям. Публичные IP не назначаются. Security group разрешает TCP 3306 только от группы Kubernetes.

Параметры MySQL:

| Параметр | Значение |
|---|---|
| Окружение | PRESTABLE |
| Версия | MySQL 8.0 |
| Профиль из условия | b1.medium — Intel Broadwell, 50% CPU |
| Диск каждого хоста | SSD, 20 ГБ |
| Начало резервного копирования | 23:59 UTC |
| Техническое обслуживание | ANYTIME |
| Защита удаления | deletion_protection и prevent_destroy |
| База | netology_db |
| Пользователь | netology, права только на netology_db |

Профиль `b1.medium` сохранён по историческому условию. В текущей таблице YC указан `b2.medium` на Cascade Lake; это другая платформа, поэтому такая замена вынесена в явный параметр, а не подставлена незаметно. Источники и особенности совместимости описаны в [Terraform README](terraform/README.md).

В managed-кластере хосты входят в общую HA-группу без каскадного `replication_source_name`. Репликацией и выбором primary управляет сервис. База и пользователь описаны отдельными ресурсами; пароль передаётся чувствительной переменной и не включён в Git.

## 2. Kubernetes, KMS и автомасштабирование

Региональный мастер имеет три локации — по одной public-подсети в `ru-central1-a`, `ru-central1-b`, `ru-central1-d`.

Создаются отдельные service account для кластера и worker-узлов. Cluster SA получает необходимые права управления и `kms.keys.encrypterDecrypter` на существующий ключ из 15.3. В `kms_provider.key_id` передаётся ID этого ключа. Такой режим шифрует Kubernetes Secrets в etcd.

Параметры группы узлов:

- runtime — containerd;
- начальный размер — 3;
- минимальный размер — 3;
- максимальный размер — 6;
- автоматические repair и upgrade включены;
- SSH и внешний Kubernetes API ограничены адресами администратора.

У YC autoscaling-группа поддерживает только одну зону. Поэтому workers используют исходную public-подсеть, а мастер остаётся трёхзонным. Это ограничение учтено в коде и тесте; три зоны для одной autoscaling-группы не задаются.

## 3. Подключение и проверка репликации

Для функциональных проверок использовал отдельный Docker-стенд: kind с тремя control-plane и тремя worker, а также MySQL 8.4 Group Replication с тремя участниками. Сценарий запуска и команды находятся в [local-lab](local-lab/README.md).

Через `kubectl` проверил доступность API, состав кластера и Pod с MySQL-клиентом. Все шесть нод получили `Ready`.

![Подключение к Kubernetes и состав кластера](screenshots/01-kubernetes.png)

MySQL работает в режиме single-primary: один primary и две secondary-реплики. Порт 3306 на хост не публикуется; серверы находятся в отдельной внутренней сети.

Создал `netology_db` и тестовую таблицу `ha_probe`. Сначала записал `before-failover`, затем из Kubernetes Pod — `from-kubernetes`. Обе записи прочитал на каждом участнике и сверил результаты.

![Три участника MySQL и запись из Kubernetes Pod](screenshots/02-replication.png)

## 4. Отказ primary и догон реплики

Остановил текущий primary `mysql-1`. Группа выбрала `mysql-3`, после чего из того же Pod записал строку `after-failover` через новый primary. Два оставшихся участника вернули одинаковые данные.

![Автоматический выбор нового primary и успешная запись](screenshots/03-mysql-failover.png)

Затем запустил `mysql-1` обратно и вернул его в группу. Он присоединился как secondary и получил все три строки, включая записанную после отказа.

![Возвращённый узел догнал репликацию](screenshots/04-mysql-rejoined.png)

| Этап | ONLINE | Primary | Данные |
|---|---:|---|---|
| Исходное состояние | 3 | mysql-1 | before-failover, from-kubernetes |
| После остановки mysql-1 | 2 | mysql-3 | Добавлена after-failover |
| После возврата mysql-1 | 3 | mysql-3 | Все три строки совпадают |

Результаты: [до отказа](results/baseline.json), [после отказа](results/mysql-failover.json), [после возврата узла](results/mysql-restored.json).

## 5. Отказ control-plane

Отдельно остановил один control-plane Kubernetes. Общий API endpoint сохранил доступность: `/readyz` вернул `ok`, запись и чтение ConfigMap прошли успешно через оставшиеся узлы.

После проверки control-plane запущен обратно. Все шесть нод снова доступны.

![API Kubernetes продолжил работу при остановке одного control-plane](screenshots/05-kubernetes-ha.png)

Исходный результат — [kubernetes-ha.json](results/kubernetes-ha.json).

## 6. Проверка Terraform

Использовал Terraform **1.13.5** и провайдер `yandex-cloud/yandex` **0.250.0**. Выполнил `init`, `fmt -check`, `validate` и пять тестов с `mock_provider` без внешней сети.

Тесты проверяют обязательную архитектуру, явную замену исторического профиля, пересечение CIDR, неправильную существующую VPC и недопустимо широкий доступ администратора. Результат — **5 passed, 0 failed**.

![Проверка Terraform и пяти сценариев](screenshots/06-terraform-check.png)

Код: [main.tf](terraform/main.tf), [variables.tf](terraform/variables.tf), [outputs.tf](terraform/outputs.tf), [пример переменных](terraform/terraform.tfvars.example), [тесты](terraform/tests/architecture.tftest.hcl).

Дополнительные задания с PHPMyAdmin, публичным LoadBalancer и AWS в эту работу не включал.
