# Terraform state for stacks that must stay readable when the house network or
# the cluster is down. Standard storage only: R2's free tier (10 GB-month, 1M
# Class A and 10M Class B operations a month) doesn't cover Infrequent Access.
# manifests/ runs a daily check that fails before usage leaves the free tier.
resource "cloudflare_r2_bucket" "state" {
  account_id    = var.cloudflare_account_id
  name          = "mosher-labs-terraform-state"
  location      = "wnam"
  storage_class = "Standard"

  lifecycle {
    prevent_destroy = true
  }
}
