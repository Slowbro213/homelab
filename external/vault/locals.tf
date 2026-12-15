locals {
  kubernetes_roles = {
    argocd             = { namespaces = ["argocd"] }
    authentik          = { namespaces = ["authentik"] }
    chess              = { namespaces = ["chess"] }
    chess-db           = { namespaces = ["databases"], service_account = "chess-db-sync" }
    cloudflare         = { namespaces = ["cloudflare"] }
    cloudflare-friend  = { namespaces = ["cloudflare-friend"] }
    cntdwn             = { namespaces = ["cntdwn"] }
    gitea              = { namespaces = ["gitea"] }
    gitea-runners      = { namespaces = ["gitea-runners"] }
    logging            = { namespaces = ["logging"] }
    monitoring         = { namespaces = ["monitoring"] }
    nats               = { namespaces = ["nats"] }
    pgadmin            = { namespaces = ["databases", "pgadmin"], service_account = "pgadmin-vault-sync" }
    postgres           = { namespaces = ["databases"] }
    programmingclub    = { namespaces = ["programmingclub"] }
    programmingclub-db = { namespaces = ["databases"], service_account = "programmingclub-db-sync" }
    redis              = { namespaces = ["redis"] }
    registry           = { namespaces = ["registry"] }
    rustfs             = { namespaces = ["rustfs"], service_account = "rustfs", policy = "rustfs-kms" }
    rustfs-sync        = { namespaces = ["rustfs"] }
    spyal              = { namespaces = ["spyal"] }
    spyal-db           = { namespaces = ["databases"], service_account = "spyal-db-sync" }
    vault-snapshot     = { namespaces = ["vault"], service_account = "vault-snapshot" }
  }
}
