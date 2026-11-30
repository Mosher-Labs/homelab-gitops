#!/usr/bin/env bash
# Compare Home Assistant's live YAML config with the copy in git.
#
# Read-only: it cats files from the running pod and diffs them against
# apps/home-assistant/config/. It never writes to the pod.
#
# Usage: apps/home-assistant/scripts/config-diff.sh
# Exit status: 0 when they match, 1 when they differ.
#
# Uses the current kubectl context, or KUBECONFIG (default ~/k3s.yaml).
set -euo pipefail

export KUBECONFIG="${KUBECONFIG:-$HOME/k3s.yaml}"
here="$(cd "$(dirname "$0")/.." && pwd)"
git_dir="$here/config"
ns=home-assistant

live_dir="$(mktemp -d)"
trap 'rm -rf "$live_dir"' EXIT

status=0
for path in "$git_dir"/*.yaml; do
  f="$(basename "$path")"
  if ! kubectl -n "$ns" exec deploy/home-assistant -c app -- \
    cat "/config/$f" >"$live_dir/$f" 2>/dev/null; then
    echo "missing in the pod: /config/$f" >&2
    status=1
    continue
  fi
  diff -u --label "git/$f" --label "live/$f" "$path" "$live_dir/$f" ||
    status=1
done

# Flag YAML files in /config that git does not track yet. secrets.yaml and
# ip_bans.yaml stay out of git on purpose.
kubectl -n "$ns" exec deploy/home-assistant -c app -- \
  sh -c 'cd /config && ls -1 *.yaml' 2>/dev/null |
  while read -r f; do
    case "$f" in secrets.yaml | ip_bans.yaml) continue ;; esac
    [ -e "$git_dir/$f" ] || echo "not in git: /config/$f"
  done

if [ "$status" -eq 0 ]; then
  echo 'live config matches git'
fi
exit "$status"
