terraform {
  required_version = "= 1.13.5"
  required_providers {
    yandex = {
      source  = "yandex-cloud/yandex"
      version = "= 0.250.0"
    }
  }
}

# Credentials only through YC_TOKEN / YC_SERVICE_ACCOUNT_KEY_FILE.
provider "yandex" {
  cloud_id  = var.cloud_id
  folder_id = var.folder_id
}
