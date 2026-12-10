#!/usr/bin/env bash
# Offline checks for the whole repo. Contacts no cluster; needs bash, python3 (with PyYAML) and helm.
# Renders the hub and the spoke with the example settings, then validates dashboards and alerts.
#   bin/check-all.sh            run everything
#   bin/check-all.sh --keep     keep the rendered manifests in ./.render for inspection
set -euo pipefail

cd "$(dirname "$0")/.."
keep=false
[ "${1:-}" = "--keep" ] && keep=true

out="$(mktemp -d)"
$keep && out=".render" && rm -rf "$out" && mkdir -p "$out"

step() { printf '\n== %s\n' "$1"; }

step "Shell syntax"
for f in bin/*.sh; do bash -n "$f"; echo "ok  $f"; done

step "Dashboards"
python3 bin/check-dashboards.py

step "Alerts"
python3 bin/check-alerts.py

step "Hub render (example settings)"
bin/hub-up.sh --dry-run --env hub/hub.env.example --out "$out/hub" >/dev/null
python3 - "$out/hub" <<'PY'
import sys, pathlib, yaml
docs = 0
for p in sorted(pathlib.Path(sys.argv[1]).glob("*")):
    for d in yaml.safe_load_all(p.read_text()):
        if d: docs += 1
print(f"ok  {docs} hub manifests parse")
PY

step "Spoke render (example cluster, all overlays)"
bin/spoke-install.sh example --dry-run --yes \
  -f collectors/k8s/traces-ebpf.yaml -f collectors/k8s/probes.yaml -f collectors/k8s/log-tuning.yaml \
  >"$out/spoke.yaml"
python3 - "$out/spoke.yaml" <<'PY'
import sys, yaml
text = open(sys.argv[1]).read()
docs = [d for d in yaml.safe_load_all(text) if d]
import re
assert re.search(r'"?cluster"?\s*=\s*"example"', text), "cluster label missing from rendered Alloy config"
assert "grafanaCloudMetrics" not in text and "host_info" not in text, "Grafana Cloud connector present"
print(f"ok  {len(docs)} spoke manifests parse, cluster label present")
PY

$keep || rm -rf "$out"
printf '\nAll checks passed.\n'
