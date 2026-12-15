path "transit/keys" {
  capabilities = ["list"]
}
path "transit/keys/rustfs" {
  capabilities = ["read"]
}
path "transit/encrypt/rustfs" {
  capabilities = ["update"]
}
path "transit/decrypt/rustfs" {
  capabilities = ["update"]
}
path "transit/keys/rustfs-internal-kms-probe" {
  capabilities = ["read"]
}
path "transit/encrypt/rustfs-internal-kms-probe" {
  capabilities = ["update"]
}
path "transit/decrypt/rustfs-internal-kms-probe" {
  capabilities = ["update"]
}
path "secret/data/rustfs/kms/transit-metadata/*" {
  capabilities = ["create", "read", "update"]
}
path "secret/metadata/rustfs/kms/transit-metadata/*" {
  capabilities = ["read"]
}

