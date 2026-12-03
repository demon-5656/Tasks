locals {
  picture_path = "${path.module}/../../clopro-02/assets/picture.png"
}

resource "yandex_kms_symmetric_key" "pictures" {
  folder_id           = var.folder_id
  name                = "clopro-15-3-pictures"
  default_algorithm   = "AES_256"
  rotation_period     = "8760h"
  deletion_protection = true

  lifecycle {
    prevent_destroy = true
  }
}

resource "yandex_kms_symmetric_key_iam_member" "storage" {
  symmetric_key_id = yandex_kms_symmetric_key.pictures.id
  role             = "kms.keys.encrypterDecrypter"
  member           = "serviceAccount:${var.storage_service_account_id}"
}

resource "yandex_storage_bucket" "pictures" {
  bucket        = var.bucket_name
  folder_id     = var.folder_id
  access_key    = var.storage_access_key
  secret_key    = var.storage_secret_key
  acl           = "private"
  force_destroy = false

  anonymous_access_flags {
    read        = false
    list        = false
    config_read = false
  }

  server_side_encryption_configuration {
    rule {
      apply_server_side_encryption_by_default {
        sse_algorithm     = "aws:kms"
        kms_master_key_id = yandex_kms_symmetric_key.pictures.id
      }
    }
  }

  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = var.state_handoff_confirmed
      error_message = "Сначала передайте единоличное управление bucket/object и существующий object state по MIGRATION.md."
    }
  }

  depends_on = [yandex_kms_symmetric_key_iam_member.storage]
}

resource "yandex_storage_object" "picture" {
  bucket       = yandex_storage_bucket.pictures.bucket
  key          = "picture.png"
  access_key   = var.storage_access_key
  secret_key   = var.storage_secret_key
  source       = local.picture_path
  source_hash  = md5("${filemd5(local.picture_path)}:${yandex_kms_symmetric_key.pictures.id}")
  content_type = "image/png"
  acl          = "private"

  lifecycle {
    prevent_destroy = true
  }

  # Wait for both default SSE and the key-level permission, not only the key.
  depends_on = [
    yandex_storage_bucket.pictures,
    yandex_kms_symmetric_key_iam_member.storage,
  ]
}
