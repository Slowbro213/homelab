# The demo makes one key per visitor (acct-<id>), one per refused photo
# (acct-incident-<id>), and one of its own (platform). It deletes the first two again.
path "transit/keys/platform" {
  capabilities = ["create", "update"]
}
path "transit/encrypt/platform" {
  capabilities = ["update"]
}
path "transit/decrypt/platform" {
  capabilities = ["update"]
}
path "transit/keys/acct-*" {
  capabilities = ["create", "update", "delete"]
}
path "transit/encrypt/acct-*" {
  capabilities = ["update"]
}
path "transit/decrypt/acct-*" {
  capabilities = ["update"]
}
