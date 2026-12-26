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

resource "cloudflare_ruleset" "redirect" {
  zone_id = local.zone_id
  name    = "default"
  kind    = "zone"
  phase   = "http_request_dynamic_redirect"

  rules = [{
    ref         = "www_to_apex"
    description = "website: www goes to the bare domain"
    action      = "redirect"
    enabled     = true
    expression  = "(http.host eq \"www.${local.zone_name}\")"
    action_parameters = {
      from_value = {
        status_code           = 301
        preserve_query_string = true
        target_url = {
          expression = "concat(\"https://${local.zone_name}\", http.request.uri.path)"
        }
      }
    }
  }]
}

resource "cloudflare_ruleset" "config" {
  zone_id = local.zone_id
  name    = "default"
  kind    = "zone"
  phase   = "http_config_settings"

  rules = [{
    ref         = "website_plain_pages"
    description = "websites: no analytics script or rewritten email links"
    action      = "set_config"
    enabled     = true
    expression  = "(http.host in {\"${local.zone_name}\" \"homelab.${local.zone_name}\"})"
    action_parameters = {
      disable_rum       = true
      email_obfuscation = false
    }
  }]
}
