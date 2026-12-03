# Стенд проверки MySQL и Kubernetes

## Состав

- MySQL 8.4 Group Replication: три участника, режим single-primary;
- kind: три control-plane и три worker;
- отдельная внутренняя Docker-сеть MySQL, без публикации порта 3306 на хост;
- Pod с MySQL-клиентом для настоящих SQL-запросов.

Метки `lab-a`, `lab-b`, `lab-d` обозначают логические зоны стенда. Для облачной схемы используются отдельные подсети и региональный managed control plane из [Terraform](../terraform).

## Запуск

Нужны Docker с Compose, Python 3.10+, kind и kubectl, совместимый с Kubernetes 1.35. В проверке использовались kind 0.33.0 и Kubernetes 1.35.8. Образы MySQL и kind закреплены по digest.

Из корня работы:

```bash
STATE="$HOME/GIT/agent-workspace/tasks/$(date +%F)-mysql-k8s-ha/scratch/runtime"
python3 local-lab/lab.py --state-dir "$STATE" up
alias labctl='python3 local-lab/lab.py --state-dir "$STATE"'
export KUBECONFIG="$STATE/kubeconfig"
kubectl get nodes
labctl check --format text
```

Скрипт не принимает существующую непустую папку состояния и не перезаписывает уже запущенный одноимённый проект. Пароли генерируются криптографически. Папка состояния имеет права `0700`, файлы с доступами — `0600`; в Git их нет.

При начальной настройке **только новых собственных экземпляров без пользовательских БД** сбрасываются GTID-транзакции инициализации. Это нужно, чтобы независимо подготовленные MySQL не пришли в группу с различной стартовой историей. Скрипт проверяет отсутствие пользовательских баз и останавливается, если они уже есть. Такой сброс нельзя применять к рабочей базе.

Для distributed recovery создаётся отдельный пользователь с SSL. Пароль recovery ограничен 32 символами. Health check выполняет аутентифицированный `SELECT 1` по TCP: один `mysqladmin ping` не подтверждает готовность входа и может сработать на временном сервере инициализации.

В MySQL создаются `netology_db`, пользователь `netology` и таблица `ha_probe`. Сначала записывается `before-failover`, затем из Pod — `from-kubernetes`. Значения читаются на всех участниках и сверяются.

## Отказы и восстановление

```bash
labctl check --output results/baseline.json --format text
labctl failover --output results/mysql-failover.json --format text
labctl restore --output results/mysql-restored.json --format text
labctl controlplane --output results/kubernetes-ha.json --format text
```

`failover` останавливает текущий MySQL primary, ждёт избрания другого и выполняет запись `after-failover` из Pod. `restore` возвращает остановленный узел в группу и проверяет догон репликации.

`controlplane` останавливает один control-plane, проверяет `/readyz` через общий API endpoint, записывает и читает ConfigMap. В `finally` узел запускается обратно. Это проверка отказа процесса узла; она не моделирует физическую потерю облачной зоны.

В скриншотах `labctl` обозначает этот же CLI, а не сохранённый текст вывода.

## Уборка

```bash
labctl down
```

Удаляются именно созданный kind-кластер, DB-проект Compose с томами, его сети и приватная папка состояния. Исходные образы Docker автоматически не очищаются: их удаление выполняется отдельно по списку ID, отсутствовавших в baseline, без глобального prune. В частности, приватный тег MySQL-клиента `netology-clopro15-4-mysql-client:8.4` не относится к чужим приложениям.
