# Read-only on exactly one path. Lets CNPG (in the `databases` namespace) materialise the
# pclub role password without widening the shared `postgres` policy.
path "secret/data/programmingclub/db" {
  capabilities = ["read"]
}

