ephemeral "vault_kv_secret_v2" "vault_oidc" {
  mount    = vault_mount.secret.path
  mount_id = vault_mount.secret.id
  name     = "vault/oidc"
}

resource "vault_jwt_auth_backend" "oidc" {
  type         = "oidc"
  path         = "oidc"
  description  = "Authentik"
  default_role = "admin"

  oidc_discovery_url            = "https://authentik-authentik-tailscale.tail27527e.ts.net/application/o/vault/"
  oidc_client_id                = "vault"
  oidc_client_secret_wo         = ephemeral.vault_kv_secret_v2.vault_oidc.data["clientSecret"]
  oidc_client_secret_wo_version = 1

  tune {
    default_lease_ttl  = "1h"
    max_lease_ttl      = "8h"
    listing_visibility = "unauth"
    token_type         = "default-service"
  }
}

resource "vault_jwt_auth_backend_role" "admin" {
  backend   = vault_jwt_auth_backend.oidc.path
  role_name = "admin"
  role_type = "oidc"

  bound_audiences = ["vault"]
  bound_claims    = { groups = "homelab-admins" }
  user_claim      = "preferred_username"
  groups_claim    = "groups"
  oidc_scopes     = ["openid", "profile", "email"]

  allowed_redirect_uris = [
    "https://vault-vault-tailscale.tail27527e.ts.net/ui/vault/auth/oidc/oidc/callback",
    "http://localhost:8250/oidc/callback",
  ]

  token_ttl     = 3600
  token_max_ttl = 28800
}

resource "vault_identity_group" "homelab_admins" {
  name     = "homelab-admins"
  type     = "external"
  policies = [vault_policy.this["admin.hcl"].name]
}

resource "vault_identity_group_alias" "homelab_admins" {
  name           = "homelab-admins"
  mount_accessor = vault_jwt_auth_backend.oidc.accessor
  canonical_id   = vault_identity_group.homelab_admins.id
}
