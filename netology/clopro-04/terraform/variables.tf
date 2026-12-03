variable "cloud_id" {
  type = string
}
variable "folder_id" {
  type = string
}
variable "network_id" {
  type        = string
  description = "Existing VPC from 15.1; must belong to folder_id."
}
variable "public_subnet_id" {
  type        = string
  description = "Existing public subnet from 15.1."
}
variable "private_subnet_id" {
  type        = string
  description = "Existing private subnet from 15.1, in the same AZ as public_subnet_id."
}
variable "private_route_table_id" {
  type        = string
  default     = null
  description = "Optional existing NAT route table from 15.1, attached only to NEW private subnets."
}
variable "additional_subnets" {
  type = map(object({ public_cidr = string, private_cidr = string }))
  default = {
    ru-central1-b = { public_cidr = "10.20.2.0/24", private_cidr = "10.20.12.0/24" }
    ru-central1-d = { public_cidr = "10.20.3.0/24", private_cidr = "10.20.13.0/24" }
  }
  description = "The OTHER two AZs (a/b/d). All CIDRs must be free across the whole existing VPC."
  validation {
    condition = length(var.additional_subnets) == 2 && alltrue([
      for z, s in var.additional_subnets : contains(["ru-central1-a", "ru-central1-b", "ru-central1-d"], z) && can(cidrnetmask(s.public_cidr)) && can(cidrnetmask(s.private_cidr))
    ])
    error_message = "Supply exactly two distinct a/b/d zones with valid IPv4 CIDRs."
  }
}
variable "kms_key_id" {
  type        = string
  description = "Existing symmetric KMS key from 15.3 (not recreated here)."
}
variable "admin_cidrs" {
  type        = list(string)
  description = "Trusted administrator IPv4 CIDRs for SSH and external Kubernetes API. No internet-wide access."
  validation {
    condition     = length(var.admin_cidrs) > 0 && alltrue([for c in var.admin_cidrs : can(cidrnetmask(c)) && try(tonumber(split("/", c)[1]) >= 8, false)])
    error_message = "Specify nonempty trusted IPv4 CIDRs, prefix /8 or narrower; do not use 0.0.0.0/0."
  }
}
variable "mysql_resource_preset_id" {
  type        = string
  default     = "b1.medium"
  description = "Legacy task profile: Broadwell, 2 vCPU at 50%, 4 GB. Explicit b2.medium override changes platform to Cascade Lake; see README."
  validation {
    condition     = contains(["b1.medium", "b2.medium"], var.mysql_resource_preset_id)
    error_message = "Use the task's b1.medium or an explicitly approved b2.medium compatibility override."
  }
}
variable "mysql_user" {
  type    = string
  default = "netology"
}
variable "mysql_password" {
  type      = string
  sensitive = true
  validation {
    condition     = length(var.mysql_password) >= 12
    error_message = "Use a unique password of at least 12 characters."
  }
}
variable "pod_cidr" {
  type    = string
  default = "10.96.0.0/16"
}
variable "service_cidr" {
  type    = string
  default = "10.112.0.0/16"
}
variable "ssh_public_key" {
  type        = string
  description = "Public key only, for the ubuntu user on worker nodes."
}
