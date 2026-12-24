output "bucket" {
  description = "Name of the state bucket, for backend \"s3\" blocks."
  value       = cloudflare_r2_bucket.state.name
}

output "s3_endpoint" {
  description = "The bucket's S3 API endpoint, for AWS_ENDPOINT_URL_S3. Sensitive because it contains the account ID."
  value       = "https://${var.cloudflare_account_id}.r2.cloudflarestorage.com"
  sensitive   = true
}
