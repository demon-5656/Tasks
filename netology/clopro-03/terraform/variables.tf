variable "folder_id" {
  type        = string
  description = "Каталог существующего бакета из 15.2."
}

variable "bucket_name" {
  type        = string
  description = "Точное имя существующего бакета pictures из 15.2, не новое имя."
  validation {
    condition     = length(trimspace(var.bucket_name)) > 0
    error_message = "Нужно имя существующего бакета."
  }
}

variable "storage_service_account_id" {
  type        = string
  description = "ID существующего storage SA из 15.2 с ролью storage.admin."
}

variable "storage_access_key" {
  type        = string
  sensitive   = true
  description = "Существующий access key storage SA; передать вне Git."
}

variable "storage_secret_key" {
  type        = string
  sensitive   = true
  description = "Существующий secret key storage SA; передать вне Git."
}

variable "state_handoff_confirmed" {
  type        = bool
  default     = false
  description = "Подтверждение ручного переноса bucket/object из старого state и остановки старого владельца; см. MIGRATION.md."
}
