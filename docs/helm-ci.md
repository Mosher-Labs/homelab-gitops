# Helm CI

`.github/workflows/helm.yml` checks every Argo CD Application that deploys a Helm chart. It runs on pull requests
and pushes to `main` that touch an `application.yaml`, the workflow, its scripts, or `ci/`. Renovate automerges
non-major chart updates once every check passes, so this workflow is what tests a chart bump before Argo CD
deploys it.

## What it checks

1. **Render.** `scripts/helm-render.sh` runs `helm template` for each Helm app the way Argo CD does: the same Helm
   version (v4.3.2, from Argo CD v3.6.3), release name (`helm.releaseName`, or the app name), destination namespace,
   CRDs included, `--kube-version 1.33.5`, and the cluster's API versions from `ci/api-versions.txt`. Values follow
   Argo CD's order: `helm.values`, then `helm.valuesObject`, then `helm.parameters`. A render error fails the job,
   and so does any `helm.*` option the script doesn't handle.
1. **Validate.** kubeconform `-strict` checks every rendered object, with custom resources checked against the
   [datreeio CRDs catalog](https://github.com/datreeio/CRDs-catalog). Only `CustomResourceDefinition` objects are
   skipped, because no schema exists for them.
1. **Diff.** The same apps are rendered from the base commit, and the rendered diff for each app goes in the job
   summary. Charts that generate random certificates or passwords show those as changes on every run.
1. **Smoke test.** For each infrastructure app whose `application.yaml` changed, a separate job creates a k3d
   cluster (k3s in Docker, the same k3s version as the homelab) and installs the chart with its real values. It
   fails unless every Deployment, DaemonSet and StatefulSet rolls out with no container in `CrashLoopBackOff` or a
   similar start-up failure. A change to the workflow, the scripts or `ci/` smoke-tests every infrastructure chart.
   Apps under `apps/` get render, validate and diff only, since they depend on sealed secrets and data on their
   volumes.

## Smoke test setup

`ci/k3d.yaml` defines the cluster: one k3s server with traefik and servicelb turned off, and the runner's D-Bus
socket mounted in, because node-exporter's systemd collector needs one and the k3s image has none. k3s already
provides what the charts expect from the homelab nodes, such as the `local-path` StorageClass. Before installing,
the job also applies the CRDs that other apps' charts install, such as ServiceMonitor.

`ci/smoke.yaml` holds per-app settings:

- `skip`: the reason an app can't be smoke-tested. `datadog` is skipped because it needs a real API key.
- `needs`: apps to install first. `opentelemetry-operator` needs `cert-manager` for its webhook certificate.

### Adding a smoke override

Only add an override when the chart's values reference something k3d can't have, such as a sealed secret or a
specific node. Create `ci/smoke-overrides/<app>.yaml`, where `<app>` is the directory name under `infrastructure/`.
It is passed to `helm install` after the app's own values, so it only needs the keys it changes. Add a comment
saying why each key is there. The current override, `kube-prometheus-stack.yaml`, lets the chart generate the
Grafana admin Secret instead of reading the sealed one.

## Running it locally

The workflow installs helm, kubeconform, k3d and yq at the versions in its `env` block, checking each download's
sha256. To install the same versions into `~/.local/bin`:

```bash
export HELM_VERSION=v4.3.2 KUBECONFORM_VERSION=v0.8.0 YQ_VERSION=v4.54.3 K3D_VERSION=v5.9.0
scripts/ci-install-tools.sh ~/.local/bin helm kubeconform yq k3d
```

Render, validate and diff:

```bash
mapfile -t apps < <(scripts/helm-render.sh list)
scripts/helm-render.sh render /tmp/render/head "${apps[@]}"
scripts/helm-render.sh validate /tmp/render/head/*.yaml

# Diff against main
git worktree add /tmp/base origin/main
mapfile -t base < <(scripts/helm-render.sh list /tmp/base)
scripts/helm-render.sh render /tmp/render/base "${base[@]}"
scripts/helm-render.sh diff /tmp/render/base /tmp/render/head
```

Smoke-test one chart in k3d (it needs Docker and a few GB of memory):

```bash
k3d cluster create --config ci/k3d.yaml --image rancher/k3s:v1.33.5-k3s1 --wait
scripts/helm-render.sh install infrastructure/loki/application.yaml
scripts/helm-render.sh check monitoring
k3d cluster delete smoke
```

## Keeping it current

- `ci/api-versions.txt` lists the API versions the cluster serves. Regenerate it after adding or removing a CRD:
  `scripts/helm-render.sh api-versions > ci/api-versions.txt`.
- When the cluster's k3s is upgraded, update `KUBE_VERSION` and `K3S_IMAGE` (with its digest) in the workflow.
- When Argo CD's bundled Helm version changes, update `HELM_VERSION` to match.
