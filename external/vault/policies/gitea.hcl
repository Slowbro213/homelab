path "secret/data/gitea/admin" {
  capabilities = ["read"]
}

path "secret/data/gitea/db" {
  capabilities = ["read"]
}

path "secret/data/gitea/app-secrets" {
  capabilities = ["read"]
}

path "secret/data/gitea/oidc" {
  capabilities = ["read"]
}
path "database/static-creds/gitea" {
  capabilities = ["read"]
}
