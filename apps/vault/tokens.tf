# The Dedup demo's platform only takes a token, not a Kubernetes login. A token made with this
# role lives as long as it is renewed within 30 days; apps/dedup/vault-token.yaml renews it
# daily, and apps/dedup/vault_secrets.py makes it.
resource "vault_token_auth_backend_role" "dedup" {
  role_name        = "dedup"
  allowed_policies = [vault_policy.this["dedup-transit.hcl"].name]
  orphan           = true
  renewable        = true
  token_period     = 2592000
  token_type       = "service"
}
