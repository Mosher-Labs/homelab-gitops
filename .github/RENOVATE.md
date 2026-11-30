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

- **Schedule:** Every 2 hours per owner (Mosher-Labs at :00, benniemosher
  at :20, and benniemosher-dev at :40 past even hours, UTC). Renovate merges
  at most one PR per repo per run, so a backlog needs several runs to clear.
- **Grouping:** Patches, pins, and digests for a repo come as one PR. Minors
  and majors stay separate.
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

### Which repos it covers

A CronJob only scans repos that have the `renovate` topic. Add the topic to
onboard a repo: `gh repo edit OWNER/REPO --add-topic renovate`.
`forkProcessing` is on, so forks with the topic are scanned too.

### Pinning

Every reference that can point at an immutable digest does:

- GitHub Actions and reusable workflows: commit SHA
  (`helpers:pinGitHubActionDigests`)
- Container images: `@sha256` digest (`docker:pinDigests`)
- pre-commit hooks: commit SHA, written as `rev: <sha>  # frozen: vX.Y.Z`.
  checkov uses the `git-tags` datasource, because the `github-tags` lookup
  fails on its tag count.

Helm charts from HTTP repos have no digest to pin. Terraform providers are
pinned by the hashes in `.terraform.lock.hcl`.

Terraform test matrices in workflows (`terraform-versions: '["1.16.5",
"1.17.2"]'`) track only the last entry. That entry is the newest version
tested. The earlier entries are the oldest version a module's
`required_version` allows, and change by hand.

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

1. **Helm CI tools** (`.github/workflows/helm.yml`):
   - kubeconform, k3d and yq versions are tracked from `# renovate:` comments. After a bump, Renovate runs
     `scripts/ci-install-tools.sh --update-checksums` to rewrite the pinned sha256 (the only command
     `allowedCommands` permits)
   - `HELM_VERSION` is not updated; it follows Argo CD's bundled Helm. See `docs/helm-ci.md`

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
