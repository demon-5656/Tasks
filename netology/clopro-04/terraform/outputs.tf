output "mysql_cluster_id" {
  value = yandex_mdb_mysql_cluster.mysql.id
}
output "mysql_hosts" {
  value = [for h in yandex_mdb_mysql_cluster.mysql.host : h.fqdn]
}
output "kubernetes_cluster_id" {
  value = yandex_kubernetes_cluster.regional.id
}
output "kubernetes_endpoint" {
  value = yandex_kubernetes_cluster.regional.master[0].external_v4_endpoint
}
output "kubectl_connect_command" {
  value = "yc managed-kubernetes cluster get-credentials --id ${yandex_kubernetes_cluster.regional.id} --external --force"
}
output "node_group_id" {
  value = yandex_kubernetes_node_group.workers.id
}
