mock_provider "yandex" {
  override_during = plan
  mock_resource "yandex_mdb_mysql_cluster" {
    defaults = { id = "mock-mysql" }
  }
  mock_resource "yandex_kubernetes_cluster" {
    defaults = { id = "mock-k8s" }
  }
}

override_data {
  target = data.yandex_vpc_subnet.public
  values = {
    id             = "public-a"
    zone           = "ru-central1-a"
    network_id     = "existing-vpc"
    v4_cidr_blocks = ["192.168.10.0/24"]
  }
}
override_data {
  target = data.yandex_vpc_subnet.private
  values = {
    id             = "private-a"
    zone           = "ru-central1-a"
    network_id     = "existing-vpc"
    v4_cidr_blocks = ["192.168.20.0/24"]
  }
}
override_resource {
  override_during = plan
  target          = yandex_vpc_subnet.public["ru-central1-b"]
  values          = { id = "public-b" }
}
override_resource {
  override_during = plan
  target          = yandex_vpc_subnet.public["ru-central1-d"]
  values          = { id = "public-d" }
}
override_resource {
  override_during = plan
  target          = yandex_vpc_subnet.private["ru-central1-b"]
  values          = { id = "private-b" }
}
override_resource {
  override_during = plan
  target          = yandex_vpc_subnet.private["ru-central1-d"]
  values          = { id = "private-d" }
}
override_resource {
  override_during = plan
  target          = yandex_vpc_security_group.k8s
  values          = { id = "mock-k8s-sg" }
}
override_resource {
  override_during = plan
  target          = yandex_vpc_security_group.mysql
  values          = { id = "mock-mysql-sg" }
}
override_resource {
  override_during = plan
  target          = yandex_iam_service_account.cluster
  values          = { id = "mock-cluster-sa" }
}
override_resource {
  override_during = plan
  target          = yandex_iam_service_account.nodes
  values          = { id = "mock-node-sa" }
}

variables {
  cloud_id               = "mock-cloud"
  folder_id              = "mock-folder"
  network_id             = "existing-vpc"
  public_subnet_id       = "public-a"
  private_subnet_id      = "private-a"
  private_route_table_id = "existing-nat-route"
  kms_key_id             = "existing-15-3-key"
  admin_cidrs            = ["203.0.113.10/32"]
  ssh_public_key         = "ssh-ed25519 TEST-ONLY-NOT-A-REAL-KEY"
  mysql_password         = "NotARealPassword-OnlyMockTesting"
}

run "mandatory_architecture" {
  command = plan

  assert {
    condition = length(yandex_vpc_subnet.public) == 2 && length(yandex_vpc_subnet.private) == 2 && alltrue([
      for s in yandex_vpc_subnet.public : s.network_id == var.network_id
    ]) && alltrue([for s in yandex_vpc_subnet.private : s.network_id == var.network_id && s.route_table_id == var.private_route_table_id])
    error_message = "Only four additional subnets, in the existing VPC; optional existing private NAT route reused."
  }
  assert {
    condition     = length(yandex_mdb_mysql_cluster.mysql.host) == 3 && toset([for h in yandex_mdb_mysql_cluster.mysql.host : h.zone]) == toset(["ru-central1-a", "ru-central1-b", "ru-central1-d"]) && toset([for h in yandex_mdb_mysql_cluster.mysql.host : h.subnet_id]) == toset(["private-a", "private-b", "private-d"])
    error_message = "Three MySQL hosts must occupy three separate private AZs/subnets."
  }
  assert {
    condition     = alltrue([for h in yandex_mdb_mysql_cluster.mysql.host : h.assign_public_ip == false && (h.replication_source_name == null || h.replication_source_name == "")])
    error_message = "MySQL has no public IPs and uses the managed HA replication group, not cascade replication."
  }
  assert {
    condition     = yandex_mdb_mysql_cluster.mysql.environment == "PRESTABLE" && yandex_mdb_mysql_cluster.mysql.resources[0].resource_preset_id == "b1.medium" && yandex_mdb_mysql_cluster.mysql.resources[0].disk_size == 20 && yandex_mdb_mysql_cluster.mysql.resources[0].disk_type_id == "network-ssd"
    error_message = "Preserve the historical Broadwell/50% profile and 20 GB disks."
  }
  assert {
    condition     = yandex_mdb_mysql_cluster.mysql.backup_window_start[0].hours == 23 && yandex_mdb_mysql_cluster.mysql.backup_window_start[0].minutes == 59 && yandex_mdb_mysql_cluster.mysql.maintenance_window[0].type == "ANYTIME" && yandex_mdb_mysql_cluster.mysql.deletion_protection
    error_message = "Daily backup starts at 23:59 UTC, arbitrary maintenance, deletion protection enabled."
  }
  assert {
    condition     = yandex_mdb_mysql_database.netology.name == "netology_db" && yandex_mdb_mysql_database.netology.cluster_id == yandex_mdb_mysql_cluster.mysql.id && yandex_mdb_mysql_user.netology.cluster_id == yandex_mdb_mysql_cluster.mysql.id && yandex_mdb_mysql_user.netology.name == var.mysql_user && yandex_mdb_mysql_user.netology.password == var.mysql_password && length(yandex_mdb_mysql_user.netology.global_permissions) == 0 && length(yandex_mdb_mysql_user.netology.permission) == 1 && one(yandex_mdb_mysql_user.netology.permission).database_name == "netology_db" && toset(one(yandex_mdb_mysql_user.netology.permission).roles) == toset(["ALL"])
    error_message = "A separate database/user must grant ALL only on netology_db; no global privileges."
  }
  assert {
    condition     = yandex_mdb_mysql_cluster.mysql.security_group_ids == toset([yandex_vpc_security_group.mysql.id]) && length(yandex_vpc_security_group.mysql.ingress) == 1 && one(yandex_vpc_security_group.mysql.ingress).protocol == "TCP" && one(yandex_vpc_security_group.mysql.ingress).port == 3306 && one(yandex_vpc_security_group.mysql.ingress).security_group_id == yandex_vpc_security_group.k8s.id && length(coalesce(one(yandex_vpc_security_group.mysql.ingress).v4_cidr_blocks, [])) == 0
    error_message = "MySQL only accepts TCP 3306 from the Kubernetes SG, not arbitrary CIDRs."
  }
  assert {
    condition     = yandex_kubernetes_cluster.regional.network_id == var.network_id && yandex_kubernetes_cluster.regional.master[0].public_ip && yandex_kubernetes_cluster.regional.master[0].regional[0].region == "ru-central1" && length(yandex_kubernetes_cluster.regional.master[0].regional[0].location) == 3 && toset([for l in yandex_kubernetes_cluster.regional.master[0].regional[0].location : l.zone]) == toset(["ru-central1-a", "ru-central1-b", "ru-central1-d"]) && toset([for l in yandex_kubernetes_cluster.regional.master[0].regional[0].location : l.subnet_id]) == toset(["public-a", "public-b", "public-d"])
    error_message = "Regional public master must have three public-subnet locations in a/b/d."
  }
  assert {
    condition     = yandex_kubernetes_cluster.regional.kms_provider[0].key_id == var.kms_key_id && yandex_kms_symmetric_key_iam_member.cluster.symmetric_key_id == var.kms_key_id && yandex_kms_symmetric_key_iam_member.cluster.role == "kms.keys.encrypterDecrypter" && yandex_kms_symmetric_key_iam_member.cluster.member == "serviceAccount:mock-cluster-sa"
    error_message = "Reuse the existing KMS key and authorize cluster SA on that key only."
  }
  assert {
    condition     = yandex_kubernetes_cluster.regional.service_account_id == yandex_iam_service_account.cluster.id && yandex_kubernetes_cluster.regional.node_service_account_id == yandex_iam_service_account.nodes.id && yandex_iam_service_account.cluster.id != yandex_iam_service_account.nodes.id && toset([for m in yandex_resourcemanager_folder_iam_member.cluster : m.role]) == toset(["k8s.clusters.agent", "vpc.publicAdmin"]) && alltrue([for m in yandex_resourcemanager_folder_iam_member.cluster : m.member == "serviceAccount:mock-cluster-sa" && m.folder_id == var.folder_id]) && yandex_resourcemanager_folder_iam_member.nodes.role == "container-registry.images.puller" && yandex_resourcemanager_folder_iam_member.nodes.member == "serviceAccount:mock-node-sa"
    error_message = "Dedicated cluster/node SAs and scoped cluster-agent/publicAdmin/image-puller roles required."
  }
  assert {
    condition     = yandex_kubernetes_node_group.workers.cluster_id == yandex_kubernetes_cluster.regional.id && yandex_kubernetes_node_group.workers.scale_policy[0].auto_scale[0].initial == 3 && yandex_kubernetes_node_group.workers.scale_policy[0].auto_scale[0].min == 3 && yandex_kubernetes_node_group.workers.scale_policy[0].auto_scale[0].max == 6 && length(yandex_kubernetes_node_group.workers.allocation_policy[0].location) == 1 && one(yandex_kubernetes_node_group.workers.allocation_policy[0].location).zone == data.yandex_vpc_subnet.public.zone
    error_message = "Workers autoscale from 3 to 6 in exactly ONE AZ, as required by YC."
  }
  assert {
    condition     = yandex_kubernetes_node_group.workers.instance_template[0].container_runtime[0].type == "containerd" && yandex_kubernetes_node_group.workers.instance_template[0].network_interface[0].nat && yandex_kubernetes_node_group.workers.instance_template[0].network_interface[0].subnet_ids == toset([var.public_subnet_id]) && yandex_kubernetes_node_group.workers.instance_template[0].network_interface[0].security_group_ids == toset([yandex_vpc_security_group.k8s.id]) && yandex_kubernetes_cluster.regional.master[0].security_group_ids == toset([yandex_vpc_security_group.k8s.id])
    error_message = "Containerd nodes use public NAT and the same Kubernetes SG as the master."
  }
  assert {
    condition     = alltrue([for r in yandex_vpc_security_group.k8s.ingress : r.port == null || !contains([22, 443, 6443], r.port) || toset(r.v4_cidr_blocks) == toset(var.admin_cidrs)]) && anytrue([for r in yandex_vpc_security_group.k8s.ingress : r.predefined_target == "self_security_group"]) && anytrue([for r in yandex_vpc_security_group.k8s.ingress : r.predefined_target == "loadbalancer_healthchecks"]) && anytrue([for r in yandex_vpc_security_group.k8s.egress : contains(r.v4_cidr_blocks, "0.0.0.0/0")])
    error_message = "Public SSH/API restricted to admin CIDRs; self, health checks and outbound access allowed."
  }
}

run "explicit_current_platform_override" {
  command = plan
  variables {
    mysql_resource_preset_id = "b2.medium"
  }
  assert {
    condition     = yandex_mdb_mysql_cluster.mysql.resources[0].resource_preset_id == "b2.medium"
    error_message = "The compatibility override must be explicit, not silently replacing the legacy default."
  }
}

run "reject_overlapping_cidrs" {
  command = plan
  variables {
    additional_subnets = {
      ru-central1-b = { public_cidr = "192.168.10.0/25", private_cidr = "10.20.12.0/24" }
      ru-central1-d = { public_cidr = "10.20.3.0/24", private_cidr = "10.20.13.0/24" }
    }
  }
  expect_failures = [yandex_vpc_subnet.public]
}

run "reject_wrong_existing_vpc" {
  command = plan
  override_data {
    target = data.yandex_vpc_subnet.private
    values = {
      id             = "private-a"
      zone           = "ru-central1-a"
      network_id     = "wrong-vpc"
      v4_cidr_blocks = ["192.168.20.0/24"]
    }
  }
  expect_failures = [yandex_vpc_subnet.public]
}

run "reject_internet_wide_admin" {
  command = plan
  variables {
    admin_cidrs = ["0.0.0.0/0"]
  }
  expect_failures = [var.admin_cidrs]
}
