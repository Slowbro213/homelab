path "secret/data/authentik/config" {
    capabilities = ["read"]
  }
path "secret/data/rustfs/oidc" {
  capabilities = ["read"]
}
path "secret/data/argocd/oidc" {
  capabilities = ["read"]
}
path "secret/data/grafana/oidc" {
  capabilities = ["read"]
}
path "secret/data/pgadmin/oidc" {
  capabilities = ["read"]
}
path "secret/data/vault/oidc" {
  capabilities = ["read"]
}
path "database/static-creds/authentik" {
  capabilities = ["read"]
}
