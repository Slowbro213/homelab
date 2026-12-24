resource "cloudflare_dns_record" "tunnel" {
  for_each = toset(local.tunnel_hostnames)

  zone_id = local.zone_id
  name    = "${each.key}.${local.zone_name}"
  type    = "CNAME"
  content = "${local.tunnel_id}.cfargotunnel.com"
  proxied = true
  ttl     = 1
}

resource "cloudflare_dns_record" "website" {
  zone_id = local.zone_id
  name    = local.zone_name
  type    = "CNAME"
  content = "${local.tunnel_id}.cfargotunnel.com"
  proxied = true
  ttl     = 1
}

resource "cloudflare_dns_record" "google_site_verification" {
  zone_id = local.zone_id
  name    = local.zone_name
  type    = "TXT"
  content = "\"google-site-verification=YPM0F1XmQ87MegmtATkBOp-PunSQ2R1stx-V9dCgeSE\""
  ttl     = 3600
}

resource "cloudflare_dns_record" "www" {
  zone_id = local.zone_id
  name    = "www.${local.zone_name}"
  type    = "AAAA"
  content = "100::"
  proxied = true
  ttl     = 1
}
