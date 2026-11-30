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
1. **Smoke test.** For each infrastructure app whose `application.yaml` changed, a separate job creates a kind
   cluster (Kubernetes 1.33), installs the chart with its real values, and fails unless every Deployment, DaemonSet
   and StatefulSet rolls out with no container in `CrashLoopBackOff` or a similar start-up failure. A change to the
   workflow, the scripts or `ci/` smoke-tests every infrastructure chart. Apps under `apps/` get render, validate
   and diff only, since they depend on sealed secrets and data on their volumes.

## Smoke test setup

Before installing, the job makes kind look like the k3s nodes (`helm-render.sh prepare-kind`): a `local-path`
StorageClass, the `node-role.kubernetes.io/control-plane=true` label, and the k3s certificate directories.
`ci/kind.yaml` mounts the runner's D-Bus socket into the node, because node-exporter's systemd collector needs one
and the kind image has none. It also
applies the CRDs that other apps' charts install, such as ServiceMonitor.

`ci/smoke.yaml` holds per-app settings:

- `skip`: the reason an app can't be smoke-tested. `datadog` is skipped because it needs a real API key.
- `needs`: apps to install first. `opentelemetry-operator` needs `cert-manager` for its webhook certificate.

### Adding a smoke override

Only add an override when the chart's values reference something kind can't have, such as a sealed secret or a
specific node. Create `ci/smoke-overrides/<app>.yaml`, where `<app>` is the directory name under `infrastructure/`.
It is passed to `helm install` after the app's own values, so it only needs the keys it changes. Add a comment
saying why each key is there. The current override, `kube-prometheus-stack.yaml`, lets the chart generate the
Grafana admin Secret instead of reading the sealed one.

## Running it locally

The workflow installs helm, kubeconform, kind and yq at the versions in its `env` block, checking each download's
sha256. To install the same versions into `~/.local/bin`:

```bash
export HELM_VERSION=v4.3.2 KUBECONFORM_VERSION=v0.8.0 YQ_VERSION=v4.54.3 KIND_VERSION=v0.32.0
scripts/ci-install-tools.sh ~/.local/bin helm kubeconform yq kind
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

Smoke-test one chart in kind (it needs Docker and a few GB of memory):

```bash
kind create cluster --image kindest/node:v1.33.12 --config ci/kind.yaml
scripts/helm-render.sh prepare-kind
scripts/helm-render.sh install infrastructure/loki/application.yaml
scripts/helm-render.sh check monitoring
kind delete cluster
```

## Keeping it current

- `ci/api-versions.txt` lists the API versions the cluster serves. Regenerate it after adding or removing a CRD:
  `scripts/helm-render.sh api-versions > ci/api-versions.txt`.
- When the cluster moves to a new Kubernetes minor version, update `KUBE_VERSION` and `KIND_NODE_IMAGE` in the
  workflow, along with `KIND_VERSION` if a newer kind is needed for that node image.
- When Argo CD's bundled Helm version changes, update `HELM_VERSION` to match.
