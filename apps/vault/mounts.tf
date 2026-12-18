resource "vault_mount" "secret" {
  path = "secret"
  type = "kv"

  options = {
    version = "2"
  }

  listing_visibility = "hidden"

  lifecycle {
    prevent_destroy = true
  }
}

resource "vault_kv_secret_backend_v2" "secret" {
  mount        = vault_mount.secret.path
  max_versions = 10
  cas_required = true
}

resource "vault_mount" "transit" {
  path = "transit"
  type = "transit"

  lifecycle {
    prevent_destroy = true
  }
}

resource "vault_transit_secret_backend_key" "rustfs" {
  backend            = vault_mount.transit.path
  name               = "rustfs"
  type               = "aes256-gcm96"
  auto_rotate_period = 7776000
  deletion_allowed   = false
  exportable         = false

  lifecycle {
    prevent_destroy = true
  }
}

resource "vault_transit_secret_backend_key" "vso_client_cache" {
  backend            = vault_mount.transit.path
  name               = "vso-client-cache"
  type               = "aes256-gcm96"
  auto_rotate_period = 7776000
}

resource "vault_audit" "stdout" {
  type        = "file"
  path        = "stdout"
  description = "Audit stream to stdout, collected by Alloy into Loki"

  options = {
    file_path = "stdout"
  }
}
