# Read-only on exactly one path. Lets CNPG (in the `databases` namespace) materialise the
# spyal role password without widening the shared `postgres` policy.
path "secret/data/spyal/db" {
  capabilities = ["read"]
}

