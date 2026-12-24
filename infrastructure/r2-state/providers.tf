terraform {
  required_version = "1.17.3"

  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "5.29.0"
    }
  }

  # This stack's own state stays in the cluster, like the other stacks here.
  # Only the state of stacks that must survive a network outage (homelab-unifi)
  # goes into the bucket it creates.
  backend "kubernetes" {
    # checkov:skip=CKV_SECRET_6: The suffix of the state Secret's name, not a secret value
    secret_suffix = "r2-state"
    namespace     = "terraform-state"
    config_path   = "~/k3s.yaml"
  }
}

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}
