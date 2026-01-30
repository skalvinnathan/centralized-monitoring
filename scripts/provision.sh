#!/usr/bin/env bash
set -euo pipefail

# Flexible CLI for provisioning Grafana with named arguments.
# Supports both positional and --key=value style for CI/CD and manual use.

usage() {
  cat <<EOF
Usage:
  bash scripts/provision.sh [--GRAFANA_URL ...] [--GRAFANA_USERNAME ...] [--GRAFANA_PASSWORD ...] [--GRAFANA_TOKEN ...]
                           [--CENTRAL_FOLDER ...] [--CLUSTER_NAME ...] [--TEMPO_URL ...] [--PROM_URL ...] [--LOKI_URL ...] [--DRY_RUN ...]
                           [--REGION ...] [--STATUS ...] [--MONITOR ...] [--NODES ...] [--POOLS ...] [--PODS ...] [--DASHBOARD ...]

All arguments are optional if provided as --key=value. If both are used, named args take precedence.

Example:
  bash scripts/provision.sh --GRAFANA_URL=https://grafana.example.com --GRAFANA_USERNAME=admin --GRAFANA_PASSWORD=admin --CENTRAL_FOLDER=Central --CLUSTER_NAME=prod --PROM_URL=https://prom.prod:9090 --LOKI_URL=https://loki.prod:3100 --TEMPO_URL=https://tempo.prod:3200 --REGION="East US" --STATUS="✅ Running" --MONITOR="✅ Active" --NODES=20 --POOLS=3 --PODS="374 / 42 / 419" --DASHBOARD="https://grafana.example.com/d/aks-prod" --DRY_RUN=false

EOF
}

# Default values
GRAFANA_URL=""
GRAFANA_USERNAME=""
GRAFANA_PASSWORD=""
GRAFANA_TOKEN=""
CENTRAL_FOLDER="Central"
CLUSTER_NAME="demo"
TEMPO_URL=""
PROM_URL=""
LOKI_URL=""
DRY_RUN="true"
REGION=""
STATUS=""
MONITOR=""
NODES=""
POOLS=""
PODS=""
DASHBOARD=""

# Parse named arguments
for arg in "$@"; do
  case $arg in
    --GRAFANA_URL=*) GRAFANA_URL="${arg#*=}"; shift ;;
    --GRAFANA_USERNAME=*) GRAFANA_USERNAME="${arg#*=}"; shift ;;
    --GRAFANA_PASSWORD=*) GRAFANA_PASSWORD="${arg#*=}"; shift ;;
    --GRAFANA_TOKEN=*) GRAFANA_TOKEN="${arg#*=}"; shift ;;
    --CENTRAL_FOLDER=*) CENTRAL_FOLDER="${arg#*=}"; shift ;;
    --CLUSTER_NAME=*) CLUSTER_NAME="${arg#*=}"; shift ;;
    --TEMPO_URL=*) TEMPO_URL="${arg#*=}"; shift ;;
    --PROM_URL=*) PROM_URL="${arg#*=}"; shift ;;
    --LOKI_URL=*) LOKI_URL="${arg#*=}"; shift ;;
    --DRY_RUN=*) DRY_RUN="${arg#*=}"; shift ;;
    --REGION=*) REGION="${arg#*=}"; shift ;;
    --STATUS=*) STATUS="${arg#*=}"; shift ;;
    --MONITOR=*) MONITOR="${arg#*=}"; shift ;;
    --NODES=*) NODES="${arg#*=}"; shift ;;
    --POOLS=*) POOLS="${arg#*=}"; shift ;;
    --PODS=*) PODS="${arg#*=}"; shift ;;
    --DASHBOARD=*) DASHBOARD="${arg#*=}"; shift ;;
    --help|-h) usage; exit 0 ;;
  esac
done

# If any required value is still empty, try positional fallback
if [[ -z "$GRAFANA_URL" && $# -ge 1 ]]; then GRAFANA_URL="${1:-}"; fi
if [[ -z "$GRAFANA_USERNAME" && $# -ge 2 ]]; then GRAFANA_USERNAME="${2:-}"; fi
if [[ -z "$GRAFANA_PASSWORD" && $# -ge 3 ]]; then GRAFANA_PASSWORD="${3:-}"; fi
if [[ -z "$GRAFANA_TOKEN" && $# -ge 4 ]]; then GRAFANA_TOKEN="${4:-}"; fi
if [[ -z "$CENTRAL_FOLDER" && $# -ge 5 ]]; then CENTRAL_FOLDER="${5:-Central}"; fi
if [[ -z "$CLUSTER_NAME" && $# -ge 6 ]]; then CLUSTER_NAME="${6:-demo}"; fi
if [[ -z "$TEMPO_URL" && $# -ge 7 ]]; then TEMPO_URL="${7:-}"; fi
if [[ -z "$PROM_URL" && $# -ge 8 ]]; then PROM_URL="${8:-}"; fi
if [[ -z "$LOKI_URL" && $# -ge 9 ]]; then LOKI_URL="${9:-}"; fi
if [[ -z "$DRY_RUN" && $# -ge 10 ]]; then DRY_RUN="${10:-true}"; fi

if [[ -z "${GRAFANA_URL}" ]]; then
  echo "ERROR: GRAFANA_URL is required." >&2
  usage
  exit 2
fi

# Normalize DRY_RUN to flag
DRY_FLAG="--dry-run"
case "${DRY_RUN,,}" in
  false|0|no) DRY_FLAG="";;
  *) DRY_FLAG="--dry-run";;
esac

echo "Provisioning plan:"
echo "  Grafana URL     : ${GRAFANA_URL}"
echo "  Central Folder  : ${CENTRAL_FOLDER:-<root>}"
echo "  Cluster Name    : ${CLUSTER_NAME}"
echo "  Prometheus URL  : ${PROM_URL:-<none>}"
echo "  Loki URL        : ${LOKI_URL:-<none>}"
echo "  Tempo URL       : ${TEMPO_URL:-<none>}"
echo "  Region          : ${REGION:-<none>}"
echo "  Status          : ${STATUS:-<none>}"
echo "  Monitor         : ${MONITOR:-<none>}"
echo "  Nodes           : ${NODES:-<none>}"
echo "  Pools           : ${POOLS:-<none>}"
echo "  Pods            : ${PODS:-<none>}"
echo "  Dashboard       : ${DASHBOARD:-<none>}"
echo "  Mode            : $([[ -z "${DRY_FLAG}" ]] && echo LIVE || echo DRY-RUN)"

# Create a temporary config YAML with concrete values
TMP_DIR="$(mktemp -d 2>/dev/null || mktemp -d -t 'grafana-provision')"
TMP_CONFIG="${TMP_DIR}/clusters.generated.yaml"

cat > "${TMP_CONFIG}" <<YAML
grafana:
  url: ${GRAFANA_URL}
  auth:
    username: ${GRAFANA_USERNAME}
    password: ${GRAFANA_PASSWORD}
    token: ${GRAFANA_TOKEN}
  tls:
    skip_verify: false

central:
  dashboard_name: Multi-Cluster Overview
  layout: grid
  import_dashboards:
    - id: 15661
      name: Kubernetes Cluster Monitoring (English)
      source: remote
      local_path: dashboards/15661.json
      datasource_type: prometheus
    - id: 17781
      name: Loki Metrics Dashboard
      source: remote
      local_path: dashboards/17781.json
      datasource_type: loki
    - id: 18494
      name: Loki Dashboard
      source: remote
      local_path: dashboards/18494.json
      datasource_type: loki

clusters:
  - name: ${CLUSTER_NAME}
YAML

# Fetch cluster metadata from Prometheus if not provided
echo "Fetching cluster metadata from Prometheus..."

# Function to query Prometheus
query_prometheus() {
  local url="$1"
  local query="$2"
  curl -s -G --data-urlencode "query=${query}" "${url}/api/v1/query" 2>/dev/null | python3 -c "import sys, json; data=json.load(sys.stdin); print(data['data']['result'][0]['value'][1] if data.get('status')=='success' and data['data']['result'] else '0')" 2>/dev/null || echo "0"
}

# Check if Prometheus is reachable
if curl -sf "${PROM_URL}/-/healthy" >/dev/null 2>&1 || curl -sf "${PROM_URL}/api/v1/query?query=up" >/dev/null 2>&1; then
  PROM_REACHABLE=true
  echo "  ✓ Prometheus is reachable at ${PROM_URL}"

  # Fetch metrics if not provided
  if [[ -z "${STATUS}" ]]; then
    STATUS="✅ Running"
  fi
  if [[ -z "${MONITOR}" ]]; then
    MONITOR="✅ Active"
  fi

  if [[ -z "${NODES}" ]]; then
    NODES=$(query_prometheus "${PROM_URL}" "count(kube_node_info)")
    echo "  ✓ Fetched nodes: ${NODES}"
  fi

  if [[ -z "${POOLS}" ]]; then
    POOLS=$(query_prometheus "${PROM_URL}" "count(count by (label_agentpool) (kube_node_labels))")
    if [[ "${POOLS}" == "0" ]]; then
      # Fallback: try different label
      POOLS=$(query_prometheus "${PROM_URL}" "count(count by (node_pool) (kube_node_info))")
    fi
    echo "  ✓ Fetched pools: ${POOLS}"
  fi

  if [[ -z "${PODS}" ]]; then
    PODS_TOTAL=$(query_prometheus "${PROM_URL}" "count(kube_pod_info)")
    PODS_RUNNING=$(query_prometheus "${PROM_URL}" "count(kube_pod_status_phase{phase=\"Running\"})")
    # Calculate failed as total - running
    PODS_FAILED=$(python3 -c "print(max(0, int('${PODS_TOTAL}') - int('${PODS_RUNNING}')))" 2>/dev/null || echo "0")
    PODS="${PODS_RUNNING} / ${PODS_FAILED} / ${PODS_TOTAL}"
    echo "  ✓ Fetched pods: ${PODS}"
  fi
else
  echo "  ⚠ Prometheus is not reachable at ${PROM_URL}"
  if [[ -z "${STATUS}" ]]; then
    STATUS="🔴 Stopped"
  fi
  if [[ -z "${MONITOR}" ]]; then
    MONITOR="🔴 Stopped"
  fi
  if [[ -z "${NODES}" ]]; then
    NODES="0"
  fi
  if [[ -z "${POOLS}" ]]; then
    POOLS="0"
  fi
  if [[ -z "${PODS}" ]]; then
    PODS="0 / 0 / 0"
  fi
fi

# Add cluster metadata to config
if [[ -n "${REGION}" ]]; then
  echo "    region: \"${REGION}\"" >> "${TMP_CONFIG}"
fi
if [[ -n "${STATUS}" ]]; then
  echo "    status: \"${STATUS}\"" >> "${TMP_CONFIG}"
fi
if [[ -n "${MONITOR}" ]]; then
  echo "    monitor: \"${MONITOR}\"" >> "${TMP_CONFIG}"
fi
if [[ -n "${NODES}" ]]; then
  echo "    nodes: ${NODES}" >> "${TMP_CONFIG}"
fi
if [[ -n "${POOLS}" ]]; then
  echo "    pools: ${POOLS}" >> "${TMP_CONFIG}"
fi
if [[ -n "${PODS}" ]]; then
  echo "    pods: \"${PODS}\"" >> "${TMP_CONFIG}"
fi
if [[ -n "${DASHBOARD}" ]]; then
  echo "    dashboard: \"${DASHBOARD}\"" >> "${TMP_CONFIG}"
fi

# Add datasources section
cat >> "${TMP_CONFIG}" <<YAML
    datasources:
      prometheus:
        url: ${PROM_URL}
        auth:
          type: none
          username: ""
          password: ""
          token: ""
        tls:
          skip_verify: false
YAML

# Append Loki if provided
if [[ -n "${LOKI_URL}" ]]; then
  cat >> "${TMP_CONFIG}" <<YAML
      loki:
        url: ${LOKI_URL}
        auth:
          type: none
          username: ""
          password: ""
          token: ""
        tls:
          skip_verify: false
YAML
fi

# Append Tempo if provided
if [[ -n "${TEMPO_URL}" ]]; then
  cat >> "${TMP_CONFIG}" <<YAML
      tempo:
        url: ${TEMPO_URL}
        auth:
          type: none
          username: ""
          password: ""
          token: ""
        tls:
          skip_verify: false
YAML
fi

# Ensure Python deps are present (best-effort)
if ! python3 -c "import requests, yaml" 2>/dev/null; then
  echo "Installing Python dependencies (requests, pyyaml) into user site..." >&2
  python3 -m pip install --user --quiet requests pyyaml
fi

# Run the provisioner using the generated config
python3 scripts/provision_grafana.py \
  --config "${TMP_CONFIG}" \
  ${DRY_FLAG} \
  --central-folder "${CENTRAL_FOLDER}"

# Keep the generated config for troubleshooting
echo "Generated config saved at: ${TMP_CONFIG}"
echo "State file (if written) at: state/state.json"