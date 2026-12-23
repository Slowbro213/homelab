# Where visitors of the Dedup demo upload. Private: the demo signs an address per photo. Its
# access key is made by hand in the dashboard, for this bucket only, and kept in Vault.
resource "cloudflare_r2_bucket" "dedup_demo" {
  account_id = local.account_id
  name       = "dedup-demo"
}

# The demo deletes a visitor's photos itself, after a day at most. This catches what a crash
# left behind. R2 can take a day more to act on it, which still keeps the two days that the
# privacy page promises.
resource "cloudflare_r2_bucket_lifecycle" "dedup_demo" {
  account_id  = local.account_id
  bucket_name = cloudflare_r2_bucket.dedup_demo.name

  rules = [{
    id         = "expire-uploads"
    enabled    = true
    conditions = { prefix = "" }
    abort_multipart_uploads_transition = {
      condition = { type = "Age", max_age = 86400 }
    }
    delete_objects_transition = {
      condition = { type = "Age", max_age = 86400 }
    }
  }]
}

resource "cloudflare_r2_bucket_cors" "dedup_demo" {
  account_id  = local.account_id
  bucket_name = cloudflare_r2_bucket.dedup_demo.name

  rules = [{
    id = "demo-page"
    allowed = {
      origins = ["https://dedup.${local.zone_name}"]
      methods = ["GET", "PUT"]
      headers = ["content-type"]
    }
    max_age_seconds = 3600
  }]
}
