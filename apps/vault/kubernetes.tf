resource "vault_auth_backend" "kubernetes" {
  type = "kubernetes"
  path = "kubernetes"

  lifecycle {
    prevent_destroy = true
  }
}

resource "vault_kubernetes_auth_backend_config" "kubernetes" {
  backend                = vault_auth_backend.kubernetes.path
  kubernetes_host        = "https://kubernetes.default.svc"
  kubernetes_ca_cert     = file("${path.module}/kubernetes-ca.crt")
  disable_iss_validation = true
}

resource "vault_policy" "this" {
  for_each = fileset("${path.module}/policies", "*.hcl")

  name   = trimsuffix(each.value, ".hcl")
  policy = file("${path.module}/policies/${each.value}")
}

resource "vault_kubernetes_auth_backend_role" "this" {
  for_each = local.kubernetes_roles

  backend                          = vault_auth_backend.kubernetes.path
  role_name                        = each.key
  bound_service_account_names      = [lookup(each.value, "service_account", "vault-sync")]
  bound_service_account_namespaces = each.value.namespaces
  token_policies                   = [vault_policy.this["${lookup(each.value, "policy", each.key)}.hcl"].name]
  token_ttl                        = 3600
  token_period                     = lookup(each.value, "token_period", null)
}
