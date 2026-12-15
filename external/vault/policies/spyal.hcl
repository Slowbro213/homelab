path "secret/data/spyal/*" {
  capabilities = ["read"]
}
path "secret/data/redis/auth" {
  capabilities = ["read"]
}
path "database/static-creds/spyal" {
  capabilities = ["read"]
}
