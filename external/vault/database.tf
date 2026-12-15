resource "vault_mount" "database" {
  path = "database"
  type = "database"

  lifecycle {
    prevent_destroy = true
  }
}

resource "vault_database_secret_backend_connection" "postgres_ha" {
  backend       = vault_mount.database.path
  name          = "postgres-ha"
  allowed_roles = concat(keys(local.database_static_roles), ["chess"])

  verify_connection = false

  postgresql {
    connection_url          = "postgresql://{{username}}:{{password}}@postgres-ha-rw.databases.svc.cluster.local:5432/postgres?sslmode=verify-full&sslrootcert=/vault/userconfig/vault-internal-tls/ca.crt"
    username                = "vault"
    password_authentication = "scram-sha-256"
    max_open_connections    = 4
    max_connection_lifetime = 300
  }
}
