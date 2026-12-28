# R2 state bucket

This stack creates `mosher-labs-terraform-state`, a Cloudflare R2 bucket for
Terraform state that has to stay readable when the house network or the
cluster is down. homelab-unifi is its first user: that stack manages the
network the cluster sits behind. The other stacks here keep their state in
the cluster.

The bucket is sized to stay in R2's free tier: 10 GB-month of Standard
storage, 1 million Class A operations (writes and lists) and 10 million
Class B operations (reads) a month. A state file is a few hundred KB and a
plan or apply makes a few dozen requests, so normal use is far below every
limit. `manifests/` runs a daily check that fails at 80% of any limit (see
[Free-tier check](#free-tier-check)).

This stack's own state is in the cluster (`backend "kubernetes"`), like the
other stacks.

## Credentials

Three Cloudflare tokens, each with only what it needs, each in its own
1Password item in the Mosher Home vault.

1. **Terraform**, item `homelab-gitops r2-state terraform`, fields
   `credential` and `account-id`: My Profile > API Tokens > Create Token,
   custom, with **Account: Workers R2 Storage: Edit** on your account. This
   stack uses it to create the bucket.
1. **Free-tier check**, item `homelab-gitops r2-usage check`, field
   `credential`: a second custom token with only **Account: Account
   Analytics: Read**. The daily check uses it.
1. **State access**, item `homelab-unifi terraform state`, fields
   `access-key-id` and `secret-access-key`: R2 > Manage API tokens > Create
   API token, with **Object Read & Write**, applied to the
   `mosher-labs-terraform-state` bucket only. Stacks that keep state in the
   bucket use these as their S3 credentials.

If R2 isn't enabled on the account yet, the dashboard asks you to enable it
the first time you open R2. The free tier needs no paid plan, but Cloudflare
may ask for a payment method.

## Create the bucket

```bash
cd ~/Code/mosher-labs/homelab-gitops/infrastructure/r2-state
I='op://Mosher Home/homelab-gitops r2-state terraform'
export TF_VAR_cloudflare_api_token="$(op read "$I/credential")"
export TF_VAR_cloudflare_account_id="$(op read "$I/account-id")"
terraform init
terraform plan
terraform apply
```

`prevent_destroy` stops a plan that would delete the bucket and the state in
it.

## Free-tier check

`application.yaml` deploys `manifests/` to the `r2-usage` namespace. A
CronJob runs `r2_usage.py` every day at 07:00. It reads this month's R2
usage from Cloudflare's GraphQL Analytics API and fails when storage, Class A
or Class B passes 80% of its free-tier limit, or when it can't read the
usage. The failed Job raises the "Job failed" alert. Its log prints each
number:

```bash
kubectl -n r2-usage create job --from=cronjob/r2-usage r2-usage-manual
kubectl -n r2-usage logs job/r2-usage-manual
```

The check covers the whole account, not only this bucket, so anything else
that starts using R2 counts too.

### Rotate the token

To rotate the analytics token, seal the account ID and the new token again.
On battlestation, from the repo root:

```bash
V='op://Mosher Home'
A="$(op read "$V/homelab-gitops r2-state terraform/account-id")"
T="$(op read "$V/homelab-gitops r2-usage check/credential")"
kubectl create secret generic r2-usage -n r2-usage \
  --from-file=account-id=<(printf %s "$A") \
  --from-file=api-token=<(printf %s "$T") \
  --dry-run=client -o yaml |
  kubeseal --controller-namespace kube-system \
    --controller-name sealed-secrets-controller --format yaml \
    > infrastructure/r2-state/manifests/sealed-secret.yaml
unset A T
```

`--from-file` with `<(...)` keeps the values out of the process list.

Commit the file in a PR.

## Using the bucket from a stack

```hcl
terraform {
  backend "s3" {
    bucket                      = "mosher-labs-terraform-state"
    key                         = "<stack>/terraform.tfstate"
    region                      = "auto"
    use_lockfile                = true
    use_path_style              = true
    skip_credentials_validation = true
    skip_metadata_api_check     = true
    skip_region_validation      = true
    skip_requesting_account_id  = true
    skip_s3_checksum            = true
  }
}
```

The endpoint holds the account ID, so it comes from the environment instead
of the file:

```bash
V='op://Mosher Home'
A="$(op read "$V/homelab-gitops r2-state terraform/account-id")"
export AWS_ENDPOINT_URL_S3="https://$A.r2.cloudflarestorage.com"
S="$V/homelab-unifi terraform state"
export AWS_ACCESS_KEY_ID="$(op read "$S/access-key-id")"
export AWS_SECRET_ACCESS_KEY="$(op read "$S/secret-access-key")"
```

R2 doesn't keep object versions. To keep a copy of a stack's state, run
`terraform state pull > <file>` after an apply.
