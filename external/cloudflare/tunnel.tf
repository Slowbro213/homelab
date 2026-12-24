resource "cloudflare_zero_trust_tunnel_cloudflared_config" "gentoo" {
  account_id = local.account_id
  tunnel_id  = local.tunnel_id
  source     = "cloudflare"

  config = {
    ingress = concat(
      [{
        hostname = local.zone_name
        service  = local.traefik
      }],
      [for h in local.tunnel_hostnames : {
        hostname = "${h}.${local.zone_name}"
        service  = local.traefik
      }],
      [{ service = "http_status:404" }],
    )
  }
}
