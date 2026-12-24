locals {
  database_static_roles = {
    authentik       = "authentik"
    gitea           = "gitea"
    programmingclub = "pclub"
    spyal           = "spyal"
  }

  kubernetes_roles = {
    argocd                 = { namespaces = ["argocd"] }
    authentik              = { namespaces = ["authentik"] }
    chess                  = { namespaces = ["chess"], token_period = 86400 }
    cloudflare             = { namespaces = ["cloudflare"] }
    cloudflare-friend      = { namespaces = ["cloudflare-friend"] }
    cntdwn                 = { namespaces = ["cntdwn"] }
    dedup                  = { namespaces = ["dedup"] }
    ghosts                 = { namespaces = ["ghosts"] }
    gitea                  = { namespaces = ["gitea"] }
    gitea-runners          = { namespaces = ["gitea-runners"] }
    logging                = { namespaces = ["logging"] }
    monitoring             = { namespaces = ["monitoring"] }
    nats                   = { namespaces = ["nats"] }
    pgadmin                = { namespaces = ["databases", "pgadmin"], service_account = "pgadmin-vault-sync" }
    postgres               = { namespaces = ["databases"] }
    programmingclub        = { namespaces = ["programmingclub"] }
    redis                  = { namespaces = ["redis"] }
    registry               = { namespaces = ["registry"] }
    rustfs                 = { namespaces = ["rustfs"], service_account = "rustfs", policy = "rustfs-kms" }
    rustfs-sync            = { namespaces = ["rustfs"] }
    spyal                  = { namespaces = ["spyal"] }
    vault-secrets-operator = { namespaces = ["vault-secrets-operator"], service_account = "vault-secrets-operator-controller-manager" }
    vault-snapshot         = { namespaces = ["vault"], service_account = "vault-snapshot" }
    website                = { namespaces = ["website"] }
  }
}
