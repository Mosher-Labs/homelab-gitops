# Helm CI

`.github/workflows/helm.yml` checks the Helm charts that Argo CD Applications deploy. Renovate automerges
non-major chart updates once every check passes, so this workflow is what tests a chart bump before Argo CD
deploys it.

## Which apps it checks

On a pull request, it checks the Helm apps the change affects: apps whose `application.yaml` or
`ci/smoke-overrides/<app>.yaml` changed. A change to the workflow, `scripts/helm-render.sh`,
`scripts/ci-install-tools.sh`, `ci/api-versions.txt`, `ci/smoke.yaml` or `ci/k3d.yaml` checks every app. A pull
request that changes no Helm app finishes in a few seconds. On a push to `main`, every app is rendered and
validated once as a full check, and the changed infrastructure apps are smoke-tested.

The `helm` job reports the result of the whole workflow. It always runs, so it is the check to require in a
ruleset.

## What it checks

1. **Render.** `scripts/helm-render.sh` runs `helm template` for each Helm app the way Argo CD does: the same Helm
   version (v4.3.2, from Argo CD v3.6.3), release name (`helm.releaseName`, or the app name), destination namespace,
   CRDs included, `--kube-version 1.33.5`, and the cluster's API versions from `ci/api-versions.txt`. Values follow
   Argo CD's order: `helm.values`, then `helm.valuesObject`, then `helm.parameters`. A render error fails the job,
   and so does any `helm.*` option the script doesn't handle. The job also fails if a rendered CRD serves an API
   version that `ci/api-versions.txt` doesn't list, and prints the missing lines.
1. **Validate.** kubeconform `-strict` checks every rendered object, with custom resources checked against the
   [datreeio CRDs catalog](https://github.com/datreeio/CRDs-catalog), pinned to a commit in
   `scripts/helm-render.sh` that Renovate moves forward. Only `CustomResourceDefinition` objects are skipped,
   because no schema exists for them.
1. **Diff.** On pull requests, the same apps are rendered from the base commit, and the rendered diff for each app
   goes in the job summary. Charts that generate random certificates or passwords show those as changes on every
   run.
1. **Smoke test.** For each changed infrastructure app, a separate job creates a k3d cluster (k3s in Docker, the
   same k3s version as the homelab) and installs the chart with its real values. It fails unless every Deployment,
   DaemonSet and StatefulSet rolls out with no container in `CrashLoopBackOff` or a similar start-up failure. Apps
   under `apps/` get render, validate and diff only, since they depend on sealed secrets and data on their volumes.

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

The workflow installs helm, kubeconform, k3d and yq at the versions in its `env` block, checking each download
against the sha256 pinned next to the version. The script reads both from the workflow file, so to install the
same versions into `~/.local/bin`:

```bash
scripts/ci-install-tools.sh ~/.local/bin helm kubeconform yq k3d
```

Render, validate and diff (use `scripts/helm-render.sh select origin/main` instead of `list` for only the apps
your branch changes):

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

- **Tool versions.** Renovate bumps kubeconform, k3d and yq. After a bump it runs
  `scripts/ci-install-tools.sh --update-checksums`, which reads the new version's sha256 from that release's own
  checksums file and rewrites the matching `*_SHA256` line. Renovate leaves `HELM_VERSION` alone: it follows the
  Helm that Argo CD bundles, so bump it (and run `--update-checksums`) when the Argo CD chart moves.
- **Why the checksums are pinned.** CI checks every download against a value in the repo, so a release that is
  changed or replaced after the bump fails CI instead of running. Upstream is trusted once, when the bump is made,
  and the new checksum shows in the Renovate PR's diff. Reading the checksums file on every run would only catch a
  corrupted download, since an attacker who could replace a release asset could replace its checksums file too.
  The cost is that a version can't change without its checksum, which is what `--update-checksums` is for.
- **CRDs catalog.** The kubeconform schemas come from a pinned commit of the datreeio catalog. Renovate updates the
  SHA (the `# renovate: datasource=git-refs` comment above `crds_catalog` in `scripts/helm-render.sh`), and those
  digest updates automerge once CI passes.
- **`ci/api-versions.txt`** lists the API versions the cluster serves, including every served version of each
  CRD. Regenerate it from the cluster after adding or removing a CRD, and after a k3s or Kubernetes upgrade:
  `scripts/helm-render.sh api-versions > ci/api-versions.txt`. When a chart update adds a CRD version the cluster
  doesn't serve yet, CI fails on the drift check; add the lines it prints by hand in that PR.
- **k3s upgrades.** Also update `KUBE_VERSION` and `K3S_IMAGE` (with its digest) in the workflow.
