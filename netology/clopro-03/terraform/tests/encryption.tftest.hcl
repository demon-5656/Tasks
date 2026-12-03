mock_provider "yandex" {
  mock_resource "yandex_kms_symmetric_key" {
    defaults        = { id = "mock-key-a" }
    override_during = plan
  }
}

variables {
  folder_id                  = "mock-folder"
  bucket_name                = "mock-existing-15-2-pictures"
  storage_service_account_id = "mock-existing-storage-sa"
  storage_access_key         = "mock-access-not-a-credential"
  storage_secret_key         = "mock-secret-not-a-credential"
  state_handoff_confirmed    = true
}

run "encryption_contract" {
  command = plan

  assert {
    condition = (
      yandex_kms_symmetric_key.pictures.default_algorithm == "AES_256" &&
      yandex_kms_symmetric_key.pictures.rotation_period == "8760h" &&
      yandex_kms_symmetric_key.pictures.deletion_protection
    )
    error_message = "Ключ должен иметь AES-256, годовую ротацию и защиту удаления."
  }

  assert {
    condition = (
      yandex_kms_symmetric_key_iam_member.storage.symmetric_key_id == yandex_kms_symmetric_key.pictures.id &&
      yandex_kms_symmetric_key_iam_member.storage.role == "kms.keys.encrypterDecrypter" &&
      yandex_kms_symmetric_key_iam_member.storage.member == "serviceAccount:${var.storage_service_account_id}"
    )
    error_message = "Роль выдается существующему storage SA ровно на нужном ключе."
  }

  assert {
    condition = (
      yandex_storage_bucket.pictures.bucket == var.bucket_name &&
      yandex_storage_object.picture.bucket == var.bucket_name &&
      yandex_storage_bucket.pictures.folder_id == var.folder_id &&
      !yandex_storage_bucket.pictures.force_destroy
    )
    error_message = "Необходим существующий бакет 15.2 без force_destroy."
  }

  assert {
    condition = (
      yandex_storage_bucket.pictures.server_side_encryption_configuration[0].rule[0].apply_server_side_encryption_by_default[0].sse_algorithm == "aws:kms" &&
      yandex_storage_bucket.pictures.server_side_encryption_configuration[0].rule[0].apply_server_side_encryption_by_default[0].kms_master_key_id == yandex_kms_symmetric_key.pictures.id
    )
    error_message = "Default SSE-KMS должен использовать созданный ключ."
  }

  assert {
    condition = (
      yandex_storage_bucket.pictures.acl == "private" &&
      !one(yandex_storage_bucket.pictures.anonymous_access_flags).read &&
      !one(yandex_storage_bucket.pictures.anonymous_access_flags).list &&
      !one(yandex_storage_bucket.pictures.anonymous_access_flags).config_read &&
      yandex_storage_object.picture.acl == "private"
    )
    error_message = "Бакет и объект не должны быть анонимно доступны."
  }

  assert {
    condition = (
      yandex_storage_object.picture.key == "picture.png" &&
      yandex_storage_object.picture.content_type == "image/png" &&
      yandex_storage_object.picture.source == "${path.module}/../../clopro-02/assets/picture.png" &&
      yandex_storage_object.picture.source_hash == md5("${filemd5(yandex_storage_object.picture.source)}:${yandex_kms_symmetric_key.pictures.id}") &&
      yandex_storage_object.picture.source_hash != filemd5(yandex_storage_object.picture.source)
    )
    error_message = "Повторная загрузка прежнего PNG должна зависеть от KMS key ID."
  }

  assert {
    condition = (
      yandex_storage_bucket.pictures.access_key == var.storage_access_key &&
      yandex_storage_bucket.pictures.secret_key == var.storage_secret_key &&
      yandex_storage_object.picture.access_key == var.storage_access_key &&
      yandex_storage_object.picture.secret_key == var.storage_secret_key
    )
    error_message = "Оба Storage ресурса должны использовать прежние static keys."
  }

  # lifecycle/depends_on are meta-arguments, not accessible as resource attributes.
  # Assert their literal presence in the submitted configuration as well.
  assert {
    condition = (
      length(regexall("prevent_destroy\\s*=\\s*true", file("${path.module}/main.tf"))) == 3 &&
      strcontains(file("${path.module}/main.tf"), "depends_on = [yandex_kms_symmetric_key_iam_member.storage]") &&
      strcontains(file("${path.module}/main.tf"), "    yandex_storage_bucket.pictures,") &&
      strcontains(file("${path.module}/main.tf"), "    yandex_kms_symmetric_key_iam_member.storage,")
    )
    error_message = "Нужны prevent_destroy и зависимости от key IAM/default SSE."
  }
}

run "handoff_required" {
  command = plan
  variables {
    state_handoff_confirmed = false
  }
  expect_failures = [yandex_storage_bucket.pictures]
}
