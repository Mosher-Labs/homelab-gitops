# UniFi backup copy

## Overview

The UniFi gateway (192.168.87.1) makes its own backup every night at 03:30
and keeps the last 30 on its own disk. A factory reset or a dead gateway
would lose them along with the config. The `backup-copy` CronJob copies them
to `/data/backups/unifi` on battlestation, next to the Home Assistant copies.

The job only reads: it lists the backups over the gateway's local API and
downloads the ones it does not have. It keeps the newest 30. It fails, and
so shows as a failed job, when the newest backup on the gateway is more than
36 hours old.

A `.unf` file holds the whole network config, Wi-Fi passwords included, so
the folder is mode 700. `Mosher-Labs/homelab-unifi` is the readable record of
the same config, kept in git; this is the file UniFi itself can restore.

## Setup

### 1. Create an API key for the job

In UniFi, open Settings > Control Plane > Integrations and create an API key
named `unifi-backup (homelab-gitops CronJob)`. A key of its own can be
revoked without touching the one the `homelab-unifi` scripts use.
The key is saved in 1Password as `unifi-backup token` (Mosher Home vault).

### 2. Seal it

On battlestation, paste the key at the prompt:

```bash
cd ~/Code/mosher-labs/homelab-gitops
read -rs KEY && printf '%s' "$KEY" |
  kubectl create secret generic backup-copy \
    --namespace unifi-backup --from-file=api-key=/dev/stdin \
    --dry-run=client -o yaml |
  kubeseal --controller-namespace kube-system \
    --controller-name sealed-secrets-controller --format yaml \
    > apps/unifi-backup/manifests/backup-copy-sealed-secret.yaml
unset KEY
```

Commit the file to the PR.

### 3. The folder

`/data/backups/unifi` must exist and belong to uid 1000 before the first run.
It already does (it holds the manual copies from 2026-11-25 and 11-27, which
the job leaves alone because it only prunes `autobackup_*.unf`).

```bash
mkdir -p /data/backups/unifi && chmod 700 /data/backups/unifi
```

## Check it

```bash
kubectl -n unifi-backup get jobs -l batch.kubernetes.io/cronjob-name=backup-copy
ls -lh /data/backups/unifi
```

Run it now:
`kubectl -n unifi-backup create job --from=cronjob/backup-copy backup-copy-manual`.

## Restore after a reset

1. Set the gateway up again far enough to reach its UI.
2. Settings > Control Plane > Backups > Restore, and upload the newest
   `autobackup_*.unf` from `/data/backups/unifi`.
3. Check it against git: in `Mosher-Labs/homelab-unifi`, run
   `./ipmap.py verify` and `./fw.py plan`.
