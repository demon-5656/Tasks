output "bucket_name" {
  value       = yandex_storage_bucket.pictures.bucket
  description = "Тот же бакет из 15.2."
}

output "kms_key_id" {
  value       = yandex_kms_symmetric_key.pictures.id
  description = "Ключ SSE-KMS. Не удалять: зашифрованные данные станут недоступны."
}

output "object_key" {
  value       = yandex_storage_object.picture.key
  description = "Приватный объект; публичная ссылка не предоставляется."
}
