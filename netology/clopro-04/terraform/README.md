# Terraform: Managed MySQL и Managed Kubernetes

Дополняю VPC из 15.1 четырьмя подсетями: двумя public для регионального мастера и двумя private для MySQL. Исходные сеть и подсети остаются в прежнем state. Три хоста MySQL и три локации мастера размещены в разных AZ. Workers — одна autoscaling-группа: первоначально и минимум 3 узла, максимум 6.

## Входы и сеть

В `terraform.tfvars.example` — только заглушки, без пароля. Нужны:

- `cloud_id`, `folder_id`, `network_id`, `public_subnet_id`, `private_subnet_id` из 15.1. Сеть и подсети предполагаются в выбранном каталоге; обе исходные подсети — в одной зоне a/b/d.
- `additional_subnets`: две **другие** зоны и свободные CIDR public/private. Пример рассчитан на исходную `ru-central1-a`. Проверяются пересечения с исходными подсетями и Pod/Service CIDR; остальные подсети VPC нужно проверить отдельно.
- `private_route_table_id`: необязательная существующая NAT route table, назначаемая только **новым** private-подсетям. Исходная сеть не изменяется. Workers выходят в интернет через публичный NAT (`nat = true`); новая NAT-VM не создаётся.
- `kms_key_id`: существующий симметричный ключ из 15.3; ключ не создаётся заново и не импортируется.
- `admin_cidrs`: доверенные IPv4 CIDR администратора, обычно `/32`; `ssh_public_key`: открытый SSH-ключ. Внешний доступ к SSH и API 443/6443 ограничен admin CIDR. Внутренний трафик, Pod/Service и health checks разрешены отдельно по рекомендациям YC. Входящего `0.0.0.0/0` нет.
- `mysql_user`, чувствительный `mysql_password`. Пароль передаётся через `TF_VAR_mysql_password` или исключённый из Git tfvars; авторизация провайдера — `YC_TOKEN` либо `YC_SERVICE_ACCOUNT_KEY_FILE`. **Sensitive не шифрует state**: state, его копии и kubeconfig нельзя публиковать.

## Broadwell: историческое условие и текущий профиль

Условие требует **Intel Broadwell, 50% CPU**. Историческая официальная таблица YC связывает это с **`b1.medium`**: 2 vCPU, 50%, 4 ГБ RAM; диск 20 ГБ допустим. Поэтому именно `b1.medium` оставлен default и в примере.

В актуальной документации, проверенной **3 декабря 2026 года**, Broadwell/`b1.medium` уже не указан; есть **`b2.medium` — Intel Cascade Lake, 2 vCPU, 50%, 4 ГБ**. Отсутствие в таблице не заменяет проверку live API: доступность legacy-профиля для нового кластера не подтверждена. Перед отдельно разрешённым развёртыванием нужно проверить `yc managed-mysql resource-preset list` и доступность в выбранных AZ. Если legacy недоступен, замена выполняется **явно**, с признанием отличия от задания:

```hcl
mysql_resource_preset_id = "b2.medium" # Cascade Lake, НЕ Broadwell
```

Остальные параметры фиксированы: `PRESTABLE`, MySQL 8.0, SSD 20 ГБ, backup с **23:59 UTC**, обслуживание `ANYTIME`, `deletion_protection = true` и `lifecycle.prevent_destroy = true`. Все хосты входят в управляемую HA-группу (`replication_source_name` не задан): репликацию и выбор мастера обеспечивает Managed MySQL, а не самостоятельный Group Replication.

БД `netology_db` и пользователь созданы отдельными ресурсами `yandex_mdb_mysql_database` / `yandex_mdb_mysql_user`, без устаревающих inline-блоков `database`/`user`. Права `ALL` — только на эту БД, глобальных прав нет. Хосты без публичных IP; SG принимает только TCP 3306 от Kubernetes SG.

## Kubernetes

Региональный мастер имеет три `regional.location` в public-подсетях a/b/d. Версию Kubernetes выбирает сервис из поддерживаемых в канале `STABLE`; устаревшая версия из примеров не закреплена. KMS шифрует Kubernetes Secrets в etcd, а не все диски workers.

Официальное ограничение YC: **autoscaling node group размещается только в одной AZ**. Workers поэтому используют зону исходной public-подсети, мастер остаётся трёхзонным. Runtime — `containerd`, auto repair/upgrade включён. Трёхзонная отказоустойчивость workers при одной autoscaling-группе не заявляется.

Два отдельных SA: cluster SA с `k8s.clusters.agent` и `vpc.publicAdmin`, node SA с `container-registry.images.puller`. Cluster SA получает `kms.keys.encrypterDecrypter` только на существующем ключе. Кластер явно зависит от выдачи IAM-прав. Для администратора kubectl отдельно нужны собственные разрешения YC/RBAC.

## Проверка и подключение

Закреплены Terraform **1.13.5**, yandex **0.250.0** и lockfile. Архив Terraform проверен по официальному `SHA256SUMS`. Выполнены:

```bash
terraform init -backend=false -input=false
terraform fmt -check -recursive
unshare -Urn terraform validate -no-color
unshare -Urn terraform test -no-color
```

`tests/architecture.tftest.hcl` использует `mock_provider` и `command = plan` без внешней сети: проверяются параметры/размещение MySQL, права БД, сеть/SG, три локации мастера, KMS/IAM и autoscale 3–6. Отрицательные тесты проверяют пересечения CIDR, неправильную VPC и открытый всему интернету admin-доступ. Защита удаления сохраняется.

Команды подключения к созданному managed-кластеру:

```bash
yc managed-kubernetes cluster get-credentials \
  --id "$(terraform output -raw kubernetes_cluster_id)" --external --force
kubectl cluster-info
kubectl get nodes -o wide
```

Outputs: ID кластеров и группы, FQDN MySQL, внешний API endpoint и команда получения kubeconfig; без паролей/закрытых ключей. Для будущего удаления MySQL нужно осознанно снять **обе** защиты. Удаление блока ресурса из конфигурации не сохраняет гарантию `prevent_destroy`.

## Официальные источники

- Историческая таблица: `https://github.com/yandex-cloud/docs/blob/95d47b78e9ad75940c69749ca345fe63c1967dec/en/managed-mysql/concepts/instance-types.md`.
- Текущие профили: `https://yandex.cloud/en/docs/managed-mysql/concepts/instance-types`.
- Ограничение autoscaling: `https://github.com/yandex-cloud/docs/blob/master/en/_includes/managed-kubernetes/autoscaled-node-group-restriction.md`.
- IAM: `https://yandex.cloud/en/docs/managed-kubernetes/security/`; SG: `https://yandex.cloud/en/docs/managed-kubernetes/operations/connect/security-groups`.
- Схемы закреплённого провайдера: `https://github.com/yandex-cloud/terraform-provider-yandex/tree/v0.250.0/docs/resources` (`mdb_mysql_cluster`, `mdb_mysql_database`, `mdb_mysql_user`, `kubernetes_cluster`, `kubernetes_node_group`).
