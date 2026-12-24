variable "cloudflare_account_id" {
  description = "Cloudflare account ID that owns the bucket. Sourced from 1Password; see RUNBOOK.md."
  type        = string
  sensitive   = true
}

variable "cloudflare_api_token" {
  description = "Cloudflare API token scoped to Account: Workers R2 Storage: Edit. Sourced from 1Password; see RUNBOOK.md."
  type        = string
  sensitive   = true
}
