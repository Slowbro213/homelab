locals {
  backup_buckets = {
    homelab-velero   = null
    homelab-longhorn = null
    homelab-k3s      = 90
    homelab-images   = null
    homelab-postgres = null
    homelab-vault    = 30
  }
}

resource "cloudflare_r2_bucket" "backup" {
  for_each = local.backup_buckets

  account_id = local.account_id
  name       = each.key

  lifecycle {
    prevent_destroy = true
  }
}

resource "cloudflare_r2_bucket_lifecycle" "backup" {
  for_each = local.backup_buckets

  account_id  = local.account_id
  bucket_name = cloudflare_r2_bucket.backup[each.key].name

  rules = concat(
    [{
      id         = "abort-incomplete-uploads"
      enabled    = true
      conditions = { prefix = "" }
      abort_multipart_uploads_transition = {
        condition = { type = "Age", max_age = 7 * 86400 }
      }
      delete_objects_transition = null
    }],
    each.value == null ? [] : [{
      id                                 = "expire-old-backups"
      enabled                            = true
      conditions                         = { prefix = "" }
      abort_multipart_uploads_transition = null
      delete_objects_transition = {
        condition = { type = "Age", max_age = each.value * 86400 }
      }
    }],
  )
}
