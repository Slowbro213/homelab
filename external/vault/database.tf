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

resource "vault_database_secret_backend_role" "chess" {
  backend     = vault_mount.database.path
  name        = "chess"
  db_name     = vault_database_secret_backend_connection.postgres_ha.name
  default_ttl = 604800
  max_ttl     = 604800

  creation_statements = [
    "CREATE ROLE \"{{name}}\" WITH LOGIN PASSWORD '{{password}}' VALID UNTIL '{{expiration}}' IN ROLE chess;",
    "ALTER ROLE \"{{name}}\" SET role = 'chess';",
  ]

  revocation_statements = [
    "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE usename = '{{name}}';",
    "DROP ROLE IF EXISTS \"{{name}}\";",
  ]
}

resource "vault_database_secret_backend_static_role" "this" {
  for_each = local.database_static_roles

  backend           = vault_mount.database.path
  name              = each.key
  db_name           = vault_database_secret_backend_connection.postgres_ha.name
  username          = each.value
  rotation_schedule = "0 2 * * 1"
  rotation_window   = 3600
}
