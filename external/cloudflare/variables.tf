variable "chess_allowed_emails" {
  type      = list(string)
  sensitive = true
}

variable "vault_kms_access_key_id" {
  type      = string
  sensitive = true
}
