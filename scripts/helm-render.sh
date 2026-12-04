#!/usr/bin/env bash
# Render, validate, diff and smoke-install the Helm charts that Argo CD
# Applications in this repo deploy. CI runs it from
# .github/workflows/helm.yml; it also runs locally (see docs/helm-ci.md).
#
# Usage:
#   helm-render.sh list [ROOT]                list the Helm application.yaml files
#   helm-render.sh select BASE                list the Helm apps a change since BASE affects
#   helm-render.sh render OUT_DIR APP...      helm template each app to OUT_DIR/<name>.yaml
#   helm-render.sh validate FILE...           kubeconform the rendered files
#   helm-render.sh check-api-versions FILE... fail if a rendered CRD's API is missing from ci/api-versions.txt
#   helm-render.sh diff BASE_DIR HEAD_DIR     Markdown diff of two render dirs
#   helm-render.sh install APP [VALUES...]    helm install an app into the current cluster
#   helm-render.sh check NAMESPACE            fail unless every workload in NAMESPACE runs
#   helm-render.sh api-versions               regenerate ci/api-versions.txt from the cluster
#
# Needs helm, yq (mikefarah v4), and kubeconform for validate.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
api_versions_file=${API_VERSIONS_FILE:-$repo_root/ci/api-versions.txt}
# The cluster's version (k3s v1.33.5+k3s1). Argo CD passes the live
# cluster's version to helm template as --kube-version, and charts gate
# API versions and features on it.
kube_version=${KUBE_VERSION:-1.33.5}

# JSON schemas for custom resources, pinned to a commit of the datreeio
# CRDs catalog. Renovate moves the SHA to the branch's latest commit.
# renovate: datasource=git-refs depName=https://github.com/datreeio/CRDs-catalog branch=main
crds_catalog=https://raw.githubusercontent.com/datreeio/CRDs-catalog/a156431e79b70bc42c4a280a90abc1d5f1045e69

# Every chart source in the Application, single- or multi-source. A
# multi-source app here is one Helm chart plus a plain path of manifests
# from this repo; only the chart source matters for rendering.
chart_sources='(.spec.sources // [.spec.source]) | map(select(has("chart")))'

# helm.* keys this script knows how to translate. Anything else fails the
# render, so a new Argo CD option can't be silently ignored.
supported_helm_keys=' releaseName valueFiles values valuesObject parameters skipCrds
  skipTests skipSchemaValidation namespace kubeVersion apiVersions '

die() {
  echo "error: $*" >&2
  exit 1
}

cmd_list() {
  local root=${1:-$repo_root} f
  for f in "$root"/apps/*/application.yaml \
    "$root"/infrastructure/*/application.yaml; do
    [[ -f $f ]] || continue
    if [[ $(yq "$chart_sources | length" "$f") -gt 0 ]]; then
      echo "$f"
    fi
  done
}

# Files that change how every app is rendered or smoke-tested. A change
# to any of them selects every app.
ci_files='^(\.github/workflows/helm\.yml|scripts/(helm-render|ci-install-tools)\.sh|ci/(api-versions\.txt|smoke\.yaml|k3d\.yaml))$'

# Print, relative to the repo root, the Helm application.yaml files that
# the changes between BASE and HEAD affect: apps whose application.yaml
# or smoke override changed, or every app if the CI itself changed.
cmd_select() {
  local base=${1:?usage: select BASE} changed all
  changed=$(git -C "$repo_root" diff --name-only "$base" HEAD)
  all=$(cmd_list | sed "s|^$repo_root/||")
  if grep -qE "$ci_files" <<<"$changed"; then
    echo "$all"
    return
  fi
  # Keep only Helm apps that still exist, so a removed app or a plain
  # manifest app selects nothing.
  grep -Fx -f <(
    sed -nE \
      -e 's|^((apps\|infrastructure)/[^/]+/application\.yaml)$|\1|p' \
      -e 's|^ci/smoke-overrides/([^/]+)\.yaml$|infrastructure/\1/application.yaml|p' \
      <<<"$changed"
  ) <<<"$all" || true
}

# Build the helm arguments for one Application. Sets the globals app_name,
# app_ns, release, chart_ref and helm_args. MODE is "template" (render
# the way Argo CD does) or "install" (a real install into a test cluster).
build_args() {
  local file=$1 mode=$2 work=$3
  local q="$chart_sources | .[0]"
  local count repo chart version key skip_crds

  count=$(yq "$chart_sources | length" "$file")
  [[ $count -eq 1 ]] ||
    die "$file: expected one chart source, found $count"

  for key in $(yq "$q | .helm // {} | keys | .[]" "$file"); do
    [[ $supported_helm_keys == *" $key "* ]] ||
      die "$file: helm.$key is not supported by $0"
  done

  app_name=$(yq '.metadata.name' "$file")
  repo=$(yq "$q | .repoURL" "$file")
  chart=$(yq "$q | .chart" "$file")
  version=$(yq "$q | .targetRevision" "$file")
  # Argo CD uses the Application name unless helm.releaseName is set.
  release=$(yq "$q | .helm.releaseName // \"$app_name\"" "$file")
  app_ns=$(yq "($q | .helm.namespace) // .spec.destination.namespace" "$file")
  [[ $app_ns != null ]] || die "$file: no destination namespace"

  case $repo in
    oci://*) chart_ref="$repo/$chart" ;;
    http://* | https://*) chart_ref=$chart ;;
    # Argo CD treats a repoURL with no scheme as an OCI registry (the
    # repository is registered with enableOCI), e.g. ghcr.io/bjw-s-labs/helm.
    *) chart_ref="oci://$repo/$chart" ;;
  esac

  helm_args=(--namespace "$app_ns" --version "$version")
  [[ $chart_ref == oci://* ]] || helm_args+=(--repo "$repo")

  # Values, in Argo CD's precedence order: helm.valueFiles, then
  # helm.values, then helm.valuesObject (which wins), then parameters as
  # --set. A value file must come from this repo through a "ref: values"
  # source ($values/<path>), which is read from the checkout.
  local vf
  while read -r vf; do
    [[ -n $vf ]] || continue
    [[ $vf == \$values/* ]] ||
      die "$file: valueFiles entry $vf must start with \$values/"
    [[ $(yq '(.spec.sources // []) | map(select(.ref == "values")) | length' "$file") -eq 1 ]] ||
      die "$file: valueFiles needs one source with ref: values"
    [[ -f $repo_root/${vf#\$values/} ]] || die "$file: $vf not found"
    helm_args+=(--values "$repo_root/${vf#\$values/}")
  done < <(yq "$q | .helm.valueFiles // [] | .[]" "$file")
  if [[ $(yq "$q | .helm | has(\"values\")" "$file") == true ]]; then
    yq "$q | .helm.values" "$file" >"$work/$app_name-values.yaml"
    helm_args+=(--values "$work/$app_name-values.yaml")
  fi
  if [[ $(yq "$q | .helm | has(\"valuesObject\")" "$file") == true ]]; then
    yq "$q | .helm.valuesObject" "$file" >"$work/$app_name-object.yaml"
    helm_args+=(--values "$work/$app_name-object.yaml")
  fi
  local force p_value
  while IFS=$'\t' read -r force p_value; do
    [[ -n $p_value ]] || continue
    if [[ $force == true ]]; then
      helm_args+=(--set-string "$p_value")
    else
      helm_args+=(--set "$p_value")
    fi
  done < <(yq -r "$q | .helm.parameters // [] | .[] |
    [.forceString == true, .name + \"=\" + (.value | tostring)] | @tsv" "$file")

  [[ $(yq "$q | .helm.skipTests // false" "$file") == false ]] ||
    helm_args+=(--skip-tests)
  [[ $(yq "$q | .helm.skipSchemaValidation // false" "$file") == false ]] ||
    helm_args+=(--skip-schema-validation)
  skip_crds=$(yq "$q | .helm.skipCrds // false" "$file")

  if [[ $mode == template ]]; then
    # Argo CD renders CRDs from the chart's crds/ directory unless
    # helm.skipCrds is set.
    [[ $skip_crds == true ]] || helm_args+=(--include-crds)
    helm_args+=(--kube-version
      "$(yq "$q | .helm.kubeVersion // \"$kube_version\"" "$file")")
    local v
    if [[ $(yq "$q | .helm | has(\"apiVersions\")" "$file") == true ]]; then
      while read -r v; do helm_args+=(--api-versions "$v"); done \
        < <(yq "$q | .helm.apiVersions[]" "$file")
    else
      while read -r v; do helm_args+=(--api-versions "$v"); done \
        < <(grep -v -e '^#' -e '^$' "$api_versions_file")
    fi
  else
    [[ $skip_crds == false ]] || helm_args+=(--skip-crds)
  fi
}

cmd_render() {
  local out=${1:?usage: render OUT_DIR APP...}
  shift
  local work file failed=0 start
  work=$(mktemp -d)
  # shellcheck disable=SC2064 # expand $work now, while it is set
  trap "rm -rf '$work'" RETURN
  mkdir -p "$out"
  for file in "$@"; do
    start=$SECONDS
    build_args "$file" template "$work"
    if helm template "$release" "$chart_ref" "${helm_args[@]}" \
      >"$out/$app_name.yaml" 2>"$work/err"; then
      echo "ok    $app_name ($chart_ref, $((SECONDS - start))s)"
    else
      echo "FAIL  $app_name ($chart_ref)"
      sed 's/^/      /' "$work/err"
      rm -f "$out/$app_name.yaml"
      failed=1
    fi
  done
  return "$failed"
}

cmd_validate() {
  [[ $# -gt 0 ]] || die "usage: validate FILE..."
  # Kinds with no schema anywhere, skipped by name rather than with
  # -ignore-missing-schemas so every other kind must validate. Neither
  # kubernetes-json-schema nor the CRDs catalog has a schema for
  # CustomResourceDefinition itself; the API server checks those on apply.
  # Custom resources (ServiceMonitor and so on) do validate, against the
  # datreeio catalog.
  local skip=${KUBECONFORM_SKIP-CustomResourceDefinition}
  kubeconform -strict -summary -output text \
    -kubernetes-version "$kube_version" \
    -schema-location default \
    -schema-location "$crds_catalog/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" \
    ${skip:+-skip "$skip"} \
    "$@"
}

# Every API a rendered CRD serves (group/version and group/version/Kind)
# should be in ci/api-versions.txt, or helm template renders with a
# different API list than Argo CD sees once the CRD is installed.
cmd_check_api_versions() {
  [[ $# -gt 0 ]] || die "usage: check-api-versions FILE..."
  local missing
  # shellcheck disable=SC2016 # $g and $k are yq variables
  missing=$(yq -N '
    select(.kind == "CustomResourceDefinition") |
    .spec.group as $g | .spec.names.kind as $k |
    .spec.versions[] | select(.served) |
    [$g + "/" + .name, $g + "/" + .name + "/" + $k] | .[]' "$@" |
    sort -u |
    grep -vxF -f <(grep -v -e '^#' -e '^$' "$api_versions_file") || true)
  if [[ -n $missing ]]; then
    echo "::error::Rendered CRDs serve APIs that ci/api-versions.txt is missing:"
    echo "$missing"
    cat <<'MSG'
If the cluster already serves them, regenerate the file:
  scripts/helm-render.sh api-versions > ci/api-versions.txt
If this change adds them (a chart update with a new CRD version), add the
lines above to ci/api-versions.txt by hand.
MSG
    return 1
  fi
  echo "Every rendered CRD API is in ci/api-versions.txt."
}

cmd_diff() {
  local base=${1:?usage: diff BASE_DIR HEAD_DIR} head=${2:?}
  # GitHub caps a step summary at 1 MiB, so cap each app and the total.
  local max_lines=${DIFF_MAX_LINES:-400} budget=${DIFF_MAX_BYTES:-800000}
  local name b h d lines used=0 unchanged=()
  for name in $( (ls "$base" "$head" 2>/dev/null || true) |
    grep '\.yaml$' | sort -u); do
    name=${name%.yaml}
    # An app that is new, removed, or failed to render on one side diffs
    # against an empty file.
    b=$base/$name.yaml h=$head/$name.yaml
    [[ -f $b ]] || b=/dev/null
    [[ -f $h ]] || h=/dev/null
    d=$(diff -u --label "base/$name" --label "head/$name" "$b" "$h" || true)
    if [[ -z $d ]]; then
      unchanged+=("$name")
      continue
    fi
    lines=$(wc -l <<<"$d")
    printf '<details><summary><code>%s</code>: %s diff lines</summary>\n\n' \
      "$name" "$lines"
    if ((used > budget)); then
      echo 'Not shown: the summary is already at its size limit.'
    else
      echo '```diff'
      head -n "$max_lines" <<<"$d"
      ((lines <= max_lines)) || echo "... truncated, $lines lines in total"
      echo '```'
      used=$((used + $(head -n "$max_lines" <<<"$d" | wc -c)))
    fi
    printf '\n</details>\n\n'
  done
  if ((${#unchanged[@]} > 0)); then
    echo "Unchanged: ${unchanged[*]}"
  fi
}

cmd_install() {
  local file=${1:?usage: install APP [VALUES...]}
  shift
  local work extra
  work=$(mktemp -d)
  # shellcheck disable=SC2064 # expand $work now, while it is set
  trap "rm -rf '$work'" RETURN
  build_args "$file" install "$work"
  # Override files come last so they win over the app's own values.
  for extra in "$@"; do helm_args+=(--values "$extra"); done
  helm upgrade --install "$release" "$chart_ref" "${helm_args[@]}" \
    --create-namespace --wait --timeout "${SMOKE_TIMEOUT:-10m}"
}

# Wait for every Deployment, DaemonSet and StatefulSet in the namespace
# to roll out, then look for containers stuck in a crash or start-up
# failure. Prints logs of failing containers, so the reason (such as
# "flag ... cannot be repeated") is in the job log.
cmd_check() {
  local ns=${1:?usage: check NAMESPACE} w failed=0 bad pod
  for w in $(kubectl -n "$ns" get deploy,ds,sts -o name); do
    kubectl -n "$ns" rollout status "$w" \
      --timeout="${ROLLOUT_TIMEOUT:-3m}" || failed=1
  done
  # A container can pass its first readiness check and crash later.
  sleep "${SETTLE_SECONDS:-30}"
  # shellcheck disable=SC2016 # $pod is a yq variable
  bad=$(kubectl -n "$ns" get pods -o json | yq -p json -r '
    .items[] | .metadata.name as $pod |
    ((.status.initContainerStatuses // []) + (.status.containerStatuses // []))
    | .[] | select(.state.waiting.reason // "" |
      test("CrashLoopBackOff|Error|ImagePull|ErrImage|CreateContainer|RunContainer"))
    | $pod + " " + .name + " " + .state.waiting.reason')
  kubectl -n "$ns" get pods -o wide
  if [[ -n $bad ]]; then
    failed=1
    local container reason
    while read -r pod container reason; do
      echo "::error::$ns/$pod container $container is in $reason"
      kubectl -n "$ns" logs "$pod" -c "$container" --previous --tail=30 ||
        kubectl -n "$ns" logs "$pod" -c "$container" --tail=30 || true
    done <<<"$bad"
  fi
  if ((failed)); then
    kubectl -n "$ns" get events --sort-by=.lastTimestamp | tail -40
  fi
  return "$failed"
}

cmd_api_versions() {
  sed -n '/^[^#]/q;p' "$api_versions_file"
  local gv path
  {
    kubectl api-versions
    # group/version/Kind for every served version, the way Argo CD's
    # discovery lists them. kubectl api-resources only shows each
    # resource's preferred version, so read discovery per group/version.
    for gv in $(kubectl api-versions); do
      [[ $gv == */* ]] && path=/apis/$gv || path=/api/$gv
      kubectl get --raw "$path" | GV=$gv yq -p json '
        .resources[] | select(.name | contains("/") | not) |
        strenv(GV) + "/" + .kind'
    done
  } | sort -u
}

main() {
  local cmd=${1:-}
  shift || true
  case $cmd in
    list) cmd_list "$@" ;;
    select) cmd_select "$@" ;;
    render) cmd_render "$@" ;;
    validate) cmd_validate "$@" ;;
    check-api-versions) cmd_check_api_versions "$@" ;;
    diff) cmd_diff "$@" ;;
    install) cmd_install "$@" ;;
    check) cmd_check "$@" ;;
    api-versions) cmd_api_versions ;;
    *) sed -n '6,15s/^# \{0,1\}//p' "${BASH_SOURCE[0]}" >&2; exit 2 ;;
  esac
}

main "$@"
