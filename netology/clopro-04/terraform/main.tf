data "yandex_vpc_subnet" "public" {
  subnet_id = var.public_subnet_id
}
data "yandex_vpc_subnet" "private" {
  subnet_id = var.private_subnet_id
}

locals {
  public_subnets  = merge({ (data.yandex_vpc_subnet.public.zone) = var.public_subnet_id }, { for z, s in yandex_vpc_subnet.public : z => s.id })
  private_subnets = merge({ (data.yandex_vpc_subnet.private.zone) = var.private_subnet_id }, { for z, s in yandex_vpc_subnet.private : z => s.id })
  public_cidrs    = concat(tolist(data.yandex_vpc_subnet.public.v4_cidr_blocks), [for s in var.additional_subnets : s.public_cidr])
  all_cidrs       = concat(local.public_cidrs, tolist(data.yandex_vpc_subnet.private.v4_cidr_blocks), [for s in var.additional_subnets : s.private_cidr], [var.pod_cidr, var.service_cidr])
  cidr_ranges = [for c in local.all_cidrs : {
    start = sum([for i, octet in split(".", cidrhost(c, 0)) : tonumber(octet) * pow(256, 3 - i)])
    size  = pow(2, 32 - tonumber(split("/", c)[1]))
  }]
  cidrs_disjoint = alltrue(flatten([for i, a in local.cidr_ranges : [for j, b in local.cidr_ranges : i == j || a.start + a.size <= b.start || b.start + b.size <= a.start]]))
}

resource "yandex_vpc_subnet" "public" {
  for_each       = var.additional_subnets
  folder_id      = var.folder_id
  name           = "clopro04-public-${each.key}"
  zone           = each.key
  network_id     = var.network_id
  v4_cidr_blocks = [each.value.public_cidr]
  lifecycle {
    precondition {
      condition     = data.yandex_vpc_subnet.public.network_id == var.network_id && data.yandex_vpc_subnet.private.network_id == var.network_id && data.yandex_vpc_subnet.public.zone == data.yandex_vpc_subnet.private.zone && !contains(keys(var.additional_subnets), data.yandex_vpc_subnet.public.zone) && contains(["ru-central1-a", "ru-central1-b", "ru-central1-d"], data.yandex_vpc_subnet.public.zone)
      error_message = "Reuse public/private subnets from the same existing VPC and AZ; new subnets must cover the other two a/b/d zones."
    }
    precondition {
      condition     = local.cidrs_disjoint
      error_message = "Existing/new subnet, Pod and Service CIDRs must not overlap. Also check OTHER existing VPC subnets before deployment."
    }
  }
}
resource "yandex_vpc_subnet" "private" {
  for_each       = var.additional_subnets
  folder_id      = var.folder_id
  name           = "clopro04-private-${each.key}"
  zone           = each.key
  network_id     = var.network_id
  v4_cidr_blocks = [each.value.private_cidr]
  route_table_id = var.private_route_table_id
}

resource "yandex_vpc_security_group" "k8s" {
  name       = "clopro04-k8s"
  folder_id  = var.folder_id
  network_id = var.network_id
  ingress {
    description       = "Control plane / workers internal TCP and UDP"
    protocol          = "ANY"
    from_port         = 0
    to_port           = 65535
    predefined_target = "self_security_group"
  }
  ingress {
    description       = "Managed load balancer health checks"
    protocol          = "TCP"
    from_port         = 0
    to_port           = 65535
    predefined_target = "loadbalancer_healthchecks"
  }
  ingress {
    description    = "Node health ICMP from cloud private networks"
    protocol       = "ICMP"
    v4_cidr_blocks = ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]
  }
  ingress {
    description    = "Pod and Service traffic"
    protocol       = "ANY"
    from_port      = 0
    to_port        = 65535
    v4_cidr_blocks = [var.pod_cidr, var.service_cidr]
  }
  ingress {
    description    = "Regional control plane subnet traffic"
    protocol       = "ANY"
    from_port      = 0
    to_port        = 65535
    v4_cidr_blocks = local.public_cidrs
  }
  dynamic "ingress" {
    for_each = toset([22, 443, 6443])
    content {
      description    = "Trusted administrators only"
      protocol       = "TCP"
      port           = ingress.value
      v4_cidr_blocks = var.admin_cidrs
    }
  }
  egress {
    protocol       = "ANY"
    from_port      = 0
    to_port        = 65535
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}
resource "yandex_vpc_security_group" "mysql" {
  name       = "clopro04-mysql"
  folder_id  = var.folder_id
  network_id = var.network_id
  ingress {
    description       = "MySQL only from Kubernetes security group"
    protocol          = "TCP"
    port              = 3306
    security_group_id = yandex_vpc_security_group.k8s.id
  }
}

resource "yandex_mdb_mysql_cluster" "mysql" {
  name                = "clopro04-mysql"
  folder_id           = var.folder_id
  environment         = "PRESTABLE"
  network_id          = var.network_id
  version             = "8.0"
  security_group_ids  = [yandex_vpc_security_group.mysql.id]
  deletion_protection = true
  resources {
    resource_preset_id = var.mysql_resource_preset_id
    disk_type_id       = "network-ssd"
    disk_size          = 20
  }
  dynamic "host" {
    for_each = local.private_subnets
    content {
      name             = "mysql-${host.key}"
      zone             = host.key
      subnet_id        = host.value
      assign_public_ip = false
      # No replication_source_name: all hosts are in the managed HA group.
    }
  }
  backup_window_start {
    hours   = 23
    minutes = 59
  }
  maintenance_window {
    type = "ANYTIME"
  }
  lifecycle {
    prevent_destroy = true
  }
}
resource "yandex_mdb_mysql_database" "netology" {
  cluster_id = yandex_mdb_mysql_cluster.mysql.id
  name       = "netology_db"
}
resource "yandex_mdb_mysql_user" "netology" {
  cluster_id         = yandex_mdb_mysql_cluster.mysql.id
  name               = var.mysql_user
  password           = var.mysql_password
  global_permissions = []
  permission {
    database_name = yandex_mdb_mysql_database.netology.name
    roles         = ["ALL"]
  }
}

resource "yandex_iam_service_account" "cluster" {
  name      = "clopro04-k8s-cluster"
  folder_id = var.folder_id
}
resource "yandex_iam_service_account" "nodes" {
  name      = "clopro04-k8s-nodes"
  folder_id = var.folder_id
}
resource "yandex_resourcemanager_folder_iam_member" "cluster" {
  for_each  = toset(["k8s.clusters.agent", "vpc.publicAdmin"])
  folder_id = var.folder_id
  role      = each.value
  member    = "serviceAccount:${yandex_iam_service_account.cluster.id}"
}
resource "yandex_resourcemanager_folder_iam_member" "nodes" {
  folder_id = var.folder_id
  role      = "container-registry.images.puller"
  member    = "serviceAccount:${yandex_iam_service_account.nodes.id}"
}
resource "yandex_kms_symmetric_key_iam_member" "cluster" {
  symmetric_key_id = var.kms_key_id
  role             = "kms.keys.encrypterDecrypter"
  member           = "serviceAccount:${yandex_iam_service_account.cluster.id}"
}
resource "yandex_kubernetes_cluster" "regional" {
  name                    = "clopro04-regional"
  folder_id               = var.folder_id
  network_id              = var.network_id
  service_account_id      = yandex_iam_service_account.cluster.id
  node_service_account_id = yandex_iam_service_account.nodes.id
  release_channel         = "STABLE"
  cluster_ipv4_ranges     = [var.pod_cidr]
  service_ipv4_range      = var.service_cidr
  network_policy_provider = "CALICO"
  master {
    public_ip          = true
    security_group_ids = [yandex_vpc_security_group.k8s.id]
    regional {
      region = "ru-central1"
      dynamic "location" {
        for_each = local.public_subnets
        content {
          zone      = location.key
          subnet_id = location.value
        }
      }
    }
  }
  kms_provider {
    key_id = var.kms_key_id
  }
  depends_on = [yandex_resourcemanager_folder_iam_member.cluster, yandex_resourcemanager_folder_iam_member.nodes, yandex_kms_symmetric_key_iam_member.cluster]
}
resource "yandex_kubernetes_node_group" "workers" {
  cluster_id = yandex_kubernetes_cluster.regional.id
  name       = "clopro04-workers"
  instance_template {
    platform_id = "standard-v2"
    resources {
      cores         = 2
      memory        = 4
      core_fraction = 100
    }
    boot_disk {
      type = "network-ssd"
      size = 64
    }
    container_runtime {
      type = "containerd"
    }
    network_interface {
      ipv4               = true
      nat                = true
      subnet_ids         = [var.public_subnet_id]
      security_group_ids = [yandex_vpc_security_group.k8s.id]
    }
    metadata = { ssh-keys = "ubuntu:${trimspace(var.ssh_public_key)}" }
  }
  scale_policy {
    auto_scale {
      initial = 3
      min     = 3
      max     = 6
    }
  }
  # YC autoscaling permits only ONE AZ per node group, independently of master HA.
  allocation_policy {
    location {
      zone = data.yandex_vpc_subnet.public.zone
    }
  }
  maintenance_policy {
    auto_repair  = true
    auto_upgrade = true
  }
}
