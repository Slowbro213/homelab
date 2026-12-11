locals {
  tunnel_record_ids = {
    git    = "0cdac644ac7429e2593fe367ab11e46d"
    cntdwn = "9a2d1060e1b1ee54ab95da7c47f28008"
    pclub  = "0dcfaf91430d080c0ba12fd0252682ef"
    spyal  = "0877a0420c886b6f82f093e75cbc64e2"
    chess  = "34b705763dafbc1a64e5cad5308a5458"
  }
}

import {
  for_each = local.zone_settings
  to       = cloudflare_zone_setting.this[each.key]
  id       = "${local.zone_id}/${each.key}"
}

import {
  to = cloudflare_zone_setting.security_header
  id = "${local.zone_id}/security_header"
}

import {
  for_each = local.tunnel_record_ids
  to       = cloudflare_dns_record.tunnel[each.key]
  id       = "${local.zone_id}/${each.value}"
}

import {
  to = cloudflare_dns_record.google_site_verification
  id = "${local.zone_id}/694ddab61a9893865bcf638bd960e964"
}
