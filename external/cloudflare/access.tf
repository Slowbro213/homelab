resource "cloudflare_zero_trust_access_policy" "chess_owner" {
  account_id = local.account_id
  name       = "Chess owner"
  decision   = "allow"
  include    = [for e in var.chess_allowed_emails : { email = { email = e } }]

  connection_rules = {
    rdp = {}
  }
}

resource "cloudflare_zero_trust_access_application" "chess" {
  account_id       = local.account_id
  name             = "chess"
  type             = "self_hosted"
  domain           = "chess.${local.zone_name}/signin"
  session_duration = "730h"

  destinations = [
    {
      type = "public"
      uri  = "chess.${local.zone_name}/signin"
    },
    {
      type = "public"
      uri  = "chess.${local.zone_name}/api/owner/*"
    },
  ]

  path_cookie_attribute = false

  policies = [{
    id         = cloudflare_zero_trust_access_policy.chess_owner.id
    precedence = 1
  }]
}
