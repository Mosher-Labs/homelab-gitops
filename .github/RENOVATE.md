# Renovate Configuration

This repository uses [Renovate](https://docs.renovatebot.com/) for automated
dependency updates.

**Note:** This repository uses **self-hosted Renovate** deployed as a
Kubernetes CronJob. See
[infrastructure/renovate/README.md](../infrastructure/renovate/README.md) for
deployment and setup instructions.

## What Gets Updated

Renovate monitors and updates:

- **Helm Charts:** ArgoCD Applications with chart versions
- **Docker Images:** Container images in Kubernetes manifests
- **GitHub Actions:** Workflow dependencies
- **Kubernetes Manifests:** API versions and resources

## Configuration

The complete configuration is `config.json` in
[infrastructure/renovate/manifests/configmap.yaml](../infrastructure/renovate/manifests/configmap.yaml).
It applies to every repo the three CronJobs discover.

### Key Settings

- **Schedule:** One run a day per owner (Mosher-Labs 02:00, benniemosher
  03:15, and benniemosher-dev 04:00 UTC)
- **Timezone:** America/Denver
- **Auto-merge:** Minor, patch, digest, and pin updates merge on their own
  once every status check on the branch passes. Majors wait for review.
- **Release age:** Minor and patch releases wait 3 days before Renovate opens
  a PR. Security fixes and digests don't wait.
- **PR Limits:** None (creates all PRs as needed)
- **Semantic Commits:** Enabled with `chore(deps):` prefix

### How auto-merge works

`platformAutomerge` is off, so Renovate merges the PR itself on a later run
instead of turning on GitHub auto-merge. Renovate waits for every check on the
branch to pass. GitHub auto-merge only waits for required checks, and many of
our repos have none, so it would merge before CI finished.

A PR merged this way lands on the next run after its checks pass, which is
usually the next day. A failing check blocks the merge and leaves the PR open
for review.

### Package Rules

1. **Helm Charts:**
   - Minor/patch: Grouped together
   - Major: Separate PRs with `major-update` label

1. **GitHub Actions:**
   - Minor/patch: Grouped together
   - Major: Grouped separately

1. **Docker Images:**
   - Grouped together

1. **Pre-commit Hooks:**
   - Grouped together, and pinned to commit SHAs

## Enabling Renovate

### GitHub App (Recommended)

1. Go to <https://github.com/apps/renovate>
1. Click **Install** or **Configure**
1. Select **Mosher-Labs** organization
1. Choose **Only select repositories**
1. Select `homelab-gitops`
1. Click **Install** or **Save**

Renovate will automatically:

- Create a dependency dashboard issue
- Scan for updates
- Create PRs based on the schedule

### Self-Hosted (Alternative)

If you prefer to run Renovate in your cluster, see the
[self-hosted documentation](https://docs.renovatebot.com/self-hosting/).

## Dependency Dashboard

Renovate creates a "Dependency Dashboard" issue that shows:

- All pending updates
- Rate-limited/errored updates
- Manually triggered updates

Find it in Issues with title: **🤖 Renovate Dependency Dashboard**

## Manual Trigger

To manually trigger Renovate outside the schedule:

### Trigger All Updates

1. Go to the Dependency Dashboard issue
1. Check the box: **"Check this box to trigger a request for Renovate to run"**
1. Renovate will scan all dependencies and create PRs immediately
1. **Use this after initial installation** to bring all dependencies up to date

### Trigger Specific Dependency

1. Go to the Dependency Dashboard issue
1. Check the box for the specific dependency you want to update
1. Renovate will create a PR for just that dependency

## PR Workflow

1. Renovate creates PR with semantic commit message
1. Pre-commit hooks run automatically
1. Review the changes (especially major updates)
1. Merge when ready - ArgoCD will auto-sync

## Ignoring Dependencies

To ignore a specific dependency, add to `renovate.json`:

```json
{
  "packageRules": [
    {
      "matchPackageNames": ["package-name"],
      "enabled": false
    }
  ]
}
```

## Troubleshooting

### Renovate Not Running

- Check the GitHub App is installed and has access
- Verify the `renovate.json` is valid JSON
- Check the Dependency Dashboard for errors

### Too Many PRs

If you need to limit PR creation, add to `renovate.json`:

```json
{
  "prConcurrentLimit": 5,
  "prHourlyLimit": 2
}
```

Currently, no limits are set to allow all necessary PRs to be created.

### Failed Updates

Check the PR description for:

- Compatibility issues
- Breaking changes
- Migration guides

## References

- [Renovate Documentation](https://docs.renovatebot.com/)
- [Configuration Options](https://docs.renovatebot.com/configuration-options/)
- [Preset Configs](https://docs.renovatebot.com/presets/)
