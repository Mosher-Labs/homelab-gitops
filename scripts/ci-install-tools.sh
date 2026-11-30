#!/usr/bin/env bash
# Install the CLI tools the Helm workflow needs, at exact versions, and
# check each download against the sha256 in its release's checksums file.
#
# Usage: ci-install-tools.sh BIN_DIR TOOL...
#   TOOL is one of: helm kubeconform k3d yq
#
# Versions come from the environment (HELM_VERSION, KUBECONFORM_VERSION,
# K3D_VERSION, YQ_VERSION), which .github/workflows/helm.yml sets. Only
# linux/amd64 is supported, which is what the GitHub runners are.
set -euo pipefail

bin_dir=${1:?usage: ci-install-tools.sh BIN_DIR TOOL...}
shift
mkdir -p "$bin_dir"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fetch() {
  curl -fsSL --retry 3 --proto '=https' -o "$2" "$1"
}

# verify FILE SHA256
verify() {
  echo "$2  $1" | sha256sum --check --strict -
}

install_helm() {
  local v=${HELM_VERSION:?} f="helm-${HELM_VERSION}-linux-amd64.tar.gz"
  fetch "https://get.helm.sh/$f" "$work/$f"
  fetch "https://get.helm.sh/$f.sha256sum" "$work/$f.sha256sum"
  verify "$work/$f" "$(awk '{print $1}' "$work/$f.sha256sum")"
  tar -xzf "$work/$f" -C "$work" linux-amd64/helm
  install -m 0755 "$work/linux-amd64/helm" "$bin_dir/helm"
  echo "helm $v"
}

install_kubeconform() {
  local v=${KUBECONFORM_VERSION:?} f=kubeconform-linux-amd64.tar.gz
  local base="https://github.com/yannh/kubeconform/releases/download/$v"
  fetch "$base/$f" "$work/$f"
  fetch "$base/CHECKSUMS" "$work/CHECKSUMS"
  verify "$work/$f" "$(awk -v f="$f" '$2 == f {print $1}' "$work/CHECKSUMS")"
  tar -xzf "$work/$f" -C "$work" kubeconform
  install -m 0755 "$work/kubeconform" "$bin_dir/kubeconform"
  echo "kubeconform $v"
}

install_k3d() {
  local v=${K3D_VERSION:?} f=k3d-linux-amd64
  local base="https://github.com/k3d-io/k3d/releases/download/$v"
  fetch "$base/$f" "$work/$f"
  fetch "$base/checksums.txt" "$work/checksums.txt"
  # Its checksums.txt names the file _dist/k3d-linux-amd64.
  verify "$work/$f" \
    "$(awk -v f="$f" '$2 == f || $2 == "_dist/" f {print $1}' "$work/checksums.txt")"
  install -m 0755 "$work/$f" "$bin_dir/k3d"
  echo "k3d $v"
}

install_yq() {
  local v=${YQ_VERSION:?} f=yq_linux_amd64 col
  local base="https://github.com/mikefarah/yq/releases/download/$v"
  fetch "$base/$f" "$work/$f"
  fetch "$base/checksums" "$work/checksums"
  fetch "$base/checksums_hashes_order" "$work/order"
  # yq's checksums file has one line per asset: the file name, then one
  # column per hash type in the order checksums_hashes_order lists them.
  col=$(awk '$0 == "SHA-256" {print NR + 1}' "$work/order")
  verify "$work/$f" \
    "$(awk -v f="$f" -v c="$col" '$1 == f {print $c}' "$work/checksums")"
  install -m 0755 "$work/$f" "$bin_dir/yq"
  echo "yq $v"
}

for tool in "$@"; do
  case $tool in
    helm | kubeconform | k3d | yq) "install_$tool" ;;
    *) echo "unknown tool: $tool" >&2; exit 2 ;;
  esac
done
