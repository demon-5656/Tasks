terraform {
  required_version = "= 1.13.5"
  required_providers {
    yandex = {
      source  = "yandex-cloud/yandex"
      version = "= 0.250.0"
    }
  }
}

# IAM credentials are supplied externally (for example YC_TOKEN), never in Git.
provider "yandex" {
  folder_id = var.folder_id
}
