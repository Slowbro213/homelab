locals {
  account_id = "78672f558d5cdf011519e9dc5f777314"
  zone_id    = "beff018ce5b72d119e49437846d57c6a"
  zone_name  = "thanaspapa.com"
  tunnel_id  = "2f301070-f52f-48cb-8270-11ab160f3a9c"

  traefik = "http://traefik.kube-system.svc.cluster.local:80"

  tunnel_hostnames = ["git", "cntdwn", "pclub", "spyal", "chess", "ghosts", "keyhole", "homelab", "dedup", "dedup-photos"]
}
