resource "cloudflare_ruleset" "firewall_custom" {
  zone_id = local.zone_id
  name    = "default"
  kind    = "zone"
  phase   = "http_request_firewall_custom"

  rules = [{
    ref         = "vault_kms_allow_only_signed_kms"
    description = "vault-kms: block anything that is not a SigV4 KMS call with Vault's access key ID"
    action      = "block"
    enabled     = true
    expression  = "(http.host eq \"kms.${local.zone_name}\") and not (http.request.method eq \"POST\" and http.request.uri eq \"/\" and any(http.request.headers[\"x-amz-target\"][*] in {\"TrentService.DescribeKey\" \"TrentService.Encrypt\" \"TrentService.Decrypt\"}) and any(starts_with(http.request.headers[\"authorization\"][*], \"AWS4-HMAC-SHA256 Credential=${var.vault_kms_access_key_id}/\")))"
  }]
}

resource "cloudflare_ruleset" "ratelimit" {
  zone_id = local.zone_id
  name    = "default"
  kind    = "zone"
  phase   = "http_ratelimit"

  rules = [{
    ref         = "vault_kms_rate_limit"
    description = "vault-kms: rate limit per IP"
    action      = "block"
    enabled     = true
    expression  = "(http.host eq \"kms.${local.zone_name}\")"
    ratelimit = {
      characteristics     = ["cf.colo.id", "ip.src"]
      period              = 10
      requests_per_period = 20
      mitigation_timeout  = 10
      requests_to_origin  = false
    }
  }]
}
