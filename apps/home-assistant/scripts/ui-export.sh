#!/usr/bin/env bash
# Copy the dashboards and template helpers made in the Home Assistant UI into
# apps/home-assistant/ui/, so `git diff` shows what changed since the last
# export.
#
# Read-only on the pod: it cats files from /config/.storage and never writes
# there. Template helpers are pulled out of core.config_entries, which also
# holds other integrations' credentials, so only domain "template" entries are
# kept, and only their names and templates.
#
# Usage: apps/home-assistant/scripts/ui-export.sh
#
# Uses the current kubectl context, or KUBECONFIG (default ~/k3s.yaml).
set -euo pipefail

export KUBECONFIG="${KUBECONFIG:-$HOME/k3s.yaml}"
out="$(cd "$(dirname "$0")/.." && pwd)/ui"
ns=home-assistant

# Home Assistant writes these without a final newline. Add one, so an
# unchanged file stays unchanged after end-of-file-fixer.
pod_cat() {
  kubectl -n "$ns" exec deploy/home-assistant -c app -- cat "/config/.storage/$1"
  echo
}

# Dashboard list, then one file per storage-mode dashboard. Home Assistant
# calls these lovelace_dashboards and lovelace.<id>; the git copies are named
# dashboards.json and dashboard-<title>.json so they read plainly.
pod_cat lovelace_dashboards >"$out/dashboards.json"
python3 -c '
import json, re, sys
for d in json.load(sys.stdin)["data"]["items"]:
    if d.get("mode") == "storage":
        slug = re.sub(r"[^a-z0-9]+", "-", d["title"].lower()).strip("-")
        print(d["id"], slug)' <"$out/dashboards.json" |
  while read -r id slug; do
    pod_cat "lovelace.$id" >"$out/dashboard-$slug.json"
  done

pod_cat core.config_entries | python3 -c '
import json, sys
entries = json.load(sys.stdin)["data"]["entries"]
helpers = [
    {"title": e["title"], "options": e["options"]}
    for e in entries
    if e["domain"] == "template"
]
helpers.sort(key=lambda h: h["title"])
json.dump(helpers, sys.stdout, indent=2, ensure_ascii=False)
print()' >"$out/template-helpers.json"

echo "exported to $out"
