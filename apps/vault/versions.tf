terraform {
  required_version = "~> 1.12"

  required_providers {
    vault = {
      source  = "hashicorp/vault"
      version = "~> 5.14.0"
    }
  }

  backend "s3" {
    bucket = "homelab-tfstate"
    key    = "vault/terraform.tfstate"
    region = "auto"

    endpoints = {
      s3 = "https://78672f558d5cdf011519e9dc5f777314.r2.cloudflarestorage.com"
    }

    use_path_style              = true
    use_lockfile                = true
    skip_credentials_validation = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_metadata_api_check     = true
    skip_s3_checksum            = true
  }
}

provider "vault" {
  address = "https://vault-vault-tailscale.tail27527e.ts.net"
}
