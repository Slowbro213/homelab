path "secret/data/grafana/admin" {
  capabilities = ["read"]
}

path "secret/data/monitoring/alertmanager-discord" {
  capabilities = ["read"]
}

path "secret/data/loki/basic-auth" {
  capabilities = ["read"]
}

path "secret/data/grafana/oidc" {
  capabilities = ["read"]
}
