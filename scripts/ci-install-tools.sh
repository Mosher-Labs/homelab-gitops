#!/usr/bin/env bash
# Install the CLI tools the Helm workflow needs, at exact versions, and
# check each download against a sha256 pinned in the repo.
#
# Usage:
#   ci-install-tools.sh BIN_DIR TOOL...    TOOL is helm, kubeconform, k3d or yq
#   ci-install-tools.sh --update-checksums
#
# Each tool's version (HELM_VERSION, ...) and linux-amd64 sha256
# (HELM_SHA256, ...) come from the environment, or else from the env block
# of .github/workflows/helm.yml, which is where they are pinned.
#
# --update-checksums reads each pinned version, takes the sha256 from that
# release's own checksums file, and rewrites the *_SHA256 lines in
# helm.yml. Renovate runs it after bumping a version (postUpgradeTasks),
# so the new checksum shows up in the PR diff for review.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
workflow=$repo_root/.github/workflows/helm.yml
tools=(helm kubeconform k3d yq)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fetch() {
  curl -fsSL --retry 3 --proto '=https' -o "$2" "$1"
}

# setting NAME: $NAME from the environment, else from helm.yml's env block.
setting() {
  local value=${!1:-}
  if [[ -z $value ]]; then
    value=$(awk -v k="$1:" '$1 == k {print $2; exit}' "$workflow")
  fi
  [[ -n $value ]] || { echo "error: $1 is not set" >&2; exit 1; }
  echo "$value"
}

# asset_url TOOL VERSION: the linux-amd64 download.
asset_url() {
  local gh=https://github.com
  case $1 in
    helm) echo "https://get.helm.sh/helm-$2-linux-amd64.tar.gz" ;;
    kubeconform) echo "$gh/yannh/kubeconform/releases/download/$2/kubeconform-linux-amd64.tar.gz" ;;
    k3d) echo "$gh/k3d-io/k3d/releases/download/$2/k3d-linux-amd64" ;;
    yq) echo "$gh/mikefarah/yq/releases/download/$2/yq_linux_amd64" ;;
  esac
}

# upstream_sha256 TOOL VERSION: the asset's sha256 from the release's own
# checksums file. Only --update-checksums uses this.
upstream_sha256() {
  local url f col
  url=$(asset_url "$1" "$2")
  f=${url##*/}
  case $1 in
    helm)
      fetch "$url.sha256sum" "$work/sums"
      awk '{print $1}' "$work/sums"
      ;;
    kubeconform)
      fetch "${url%/*}/CHECKSUMS" "$work/sums"
      awk -v f="$f" '$2 == f {print $1}' "$work/sums"
      ;;
    k3d)
      # Its checksums.txt names the file _dist/k3d-linux-amd64.
      fetch "${url%/*}/checksums.txt" "$work/sums"
      awk -v f="$f" '$2 == f || $2 == "_dist/" f {print $1}' "$work/sums"
      ;;
    yq)
      # One line per asset: the file name, then one column per hash type,
      # in the order checksums_hashes_order lists them.
      fetch "${url%/*}/checksums" "$work/sums"
      fetch "${url%/*}/checksums_hashes_order" "$work/order"
      col=$(awk '$0 == "SHA-256" {print NR + 1}' "$work/order")
      awk -v f="$f" -v c="$col" '$1 == f {print $c}' "$work/sums"
      ;;
  esac
}

install_tool() {
  local tool=$1 bin_dir=$2 upper version sha url f
  upper=$(tr '[:lower:]' '[:upper:]' <<<"$tool")
  version=$(setting "${upper}_VERSION")
  sha=$(setting "${upper}_SHA256")
  url=$(asset_url "$tool" "$version")
  f=$work/${url##*/}
  fetch "$url" "$f"
  echo "$sha  $f" | sha256sum --check --strict -
  case $tool in
    helm) tar -xzf "$f" -C "$work" linux-amd64/helm && f=$work/linux-amd64/helm ;;
    kubeconform) tar -xzf "$f" -C "$work" kubeconform && f=$work/kubeconform ;;
  esac
  install -m 0755 "$f" "$bin_dir/$tool"
  echo "$tool $version"
}

update_checksums() {
  local tool upper version sha
  for tool in "${tools[@]}"; do
    upper=$(tr '[:lower:]' '[:upper:]' <<<"$tool")
    version=$(setting "${upper}_VERSION")
    sha=$(upstream_sha256 "$tool" "$version")
    [[ $sha =~ ^[0-9a-f]{64}$ ]] ||
      { echo "error: no sha256 for $tool $version" >&2; exit 1; }
    sed -i -E "s/^( *${upper}_SHA256: ).*/\1$sha/" "$workflow"
    echo "$tool $version $sha"
  done
}

if [[ ${1:-} == --update-checksums ]]; then
  update_checksums
  exit
fi

bin_dir=${1:?usage: ci-install-tools.sh BIN_DIR TOOL... | --update-checksums}
shift
mkdir -p "$bin_dir"
for tool in "$@"; do
  case $tool in
    helm | kubeconform | k3d | yq) install_tool "$tool" "$bin_dir" ;;
    *) echo "unknown tool: $tool" >&2; exit 2 ;;
  esac
done
