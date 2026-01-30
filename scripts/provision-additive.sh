#!/usr/bin/env bash
set -euo pipefail

# Additive provisioning script that appends or updates clusters
# instead of replacing them

usage() {
  cat <<EOF
Usage:
  bash scripts/provision-additive.sh [--GRAFANA_URL ...] [--GRAFANA_USERNAME ...] [--GRAFANA_PASSWORD ...]
                                     [--CENTRAL_FOLDER ...] [--CLUSTER_NAME ...] [--PROM_URL ...] [--LOKI_URL ...] [--TEMPO_URL ...]
                                     [--REGION ...] [--STATUS ...] [--MONITOR ...] [--NODES ...] [--POOLS ...] [--PODS ...] [--DASHBOARD ...] [--DRY_RUN ...]

This script appends or updates a cluster in the central dashboard without replacing existing clusters.

Example:
  bash scripts/provision-additive.sh --GRAFANA_URL=https://grafana.example.com --GRAFANA_USERNAME=admin --GRAFANA_PASSWORD=admin --CLUSTER_NAME=prod --PROM_URL=https://prom.prod:9090 --REGION="East US" --DRY_RUN=false

EOF
}

# Default values
GRAFANA_URL=""
GRAFANA_USERNAME=""
GRAFANA_PASSWORD=""
GRAFANA_TOKEN=""
CENTRAL_FOLDER="Central"
CLUSTER_NAME=""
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
CONFIG_FILE="config/clusters.yaml"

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

# Read Grafana URL from existing config if not provided
if [[ -z "${GRAFANA_URL}" ]] && [[ -f "${CONFIG_FILE}" ]]; then
  GRAFANA_URL=$(python3 -c "import yaml; c=yaml.safe_load(open('${CONFIG_FILE}')); print(c.get('grafana', {}).get('url', ''))" 2>/dev/null || echo "")
  GRAFANA_USERNAME=$(python3 -c "import yaml; c=yaml.safe_load(open('${CONFIG_FILE}')); print(c.get('grafana', {}).get('auth', {}).get('username', ''))" 2>/dev/null || echo "")
  GRAFANA_PASSWORD=$(python3 -c "import yaml; c=yaml.safe_load(open('${CONFIG_FILE}')); print(c.get('grafana', {}).get('auth', {}).get('password', ''))" 2>/dev/null || echo "")
fi

if [[ -z "${GRAFANA_URL}" ]]; then
  echo "ERROR: GRAFANA_URL is required (not found in config either)." >&2
  usage
  exit 2
fi

if [[ -z "${CLUSTER_NAME}" ]]; then
  echo "ERROR: CLUSTER_NAME is required." >&2
  usage
  exit 2
fi

if [[ -z "${PROM_URL}" ]]; then
  echo "ERROR: PROM_URL is required." >&2
  usage
  exit 2
fi

# Normalize DRY_RUN to flag
DRY_FLAG="--dry-run"
case "${DRY_RUN,,}" in
  false|0|no) DRY_FLAG="";;
  *) DRY_FLAG="--dry-run";;
esac

echo "Additive Provisioning Plan:"
echo "  Grafana URL     : ${GRAFANA_URL}"
echo "  Central Folder  : ${CENTRAL_FOLDER:-<root>}"
echo "  Cluster Name    : ${CLUSTER_NAME}"
echo "  Mode            : $([[ -z "${DRY_FLAG}" ]] && echo LIVE || echo DRY-RUN)"

# Fetch cluster metadata from Prometheus if not provided
echo "Fetching cluster metadata from Prometheus..."

# Function to query Prometheus
query_prometheus() {
  local url="$1"
  local query="$2"
  curl -s -G --data-urlencode "query=${query}" "${url}/api/v1/query" 2>/dev/null | python3 -c "import sys, json; data=json.load(sys.stdin); print(data['data']['result'][0]['value'][1] if data.get('status')=='success' and data['data']['result'] else '0')" 2>/dev/null || echo "0"
}

# Function to query Prometheus for label value
query_prometheus_label() {
  local url="$1"
  local query="$2"
  local label="$3"
  curl -s -G --data-urlencode "query=${query}" "${url}/api/v1/query" 2>/dev/null | python3 -c "import sys, json; data=json.load(sys.stdin); print(data['data']['result'][0]['metric'].get('${label}', 'N/A') if data.get('status')=='success' and data['data']['result'] else 'N/A')" 2>/dev/null || echo "N/A"
}

# Check if Prometheus is reachable
if curl -sf "${PROM_URL}/-/healthy" >/dev/null 2>&1 || curl -sf "${PROM_URL}/api/v1/query?query=up" >/dev/null 2>&1; then
  echo "  ✓ Prometheus is reachable at ${PROM_URL}"

  if [[ -z "${STATUS}" ]]; then
    STATUS="✅ Running"
  fi
  if [[ -z "${MONITOR}" ]]; then
    MONITOR="✅ Active"
  fi

  # Fetch region from node labels if not provided
  if [[ -z "${REGION}" ]]; then
    # Try modern label first
    REGION=$(query_prometheus_label "${PROM_URL}" "kube_node_labels" "label_topology_kubernetes_io_region")
    if [[ "${REGION}" == "N/A" ]] || [[ -z "${REGION}" ]]; then
      # Try deprecated label
      REGION=$(query_prometheus_label "${PROM_URL}" "kube_node_labels" "label_failure_domain_beta_kubernetes_io_region")
    fi
    if [[ "${REGION}" == "N/A" ]] || [[ -z "${REGION}" ]]; then
      # Try Azure-specific label
      REGION=$(query_prometheus_label "${PROM_URL}" "kube_node_labels" "label_topology_azure_com_zone")
    fi
    if [[ "${REGION}" != "N/A" ]] && [[ -n "${REGION}" ]]; then
      echo "  ✓ Fetched region: ${REGION}"
    else
      REGION="N/A"
      echo "  ⚠ Could not fetch region from Prometheus"
    fi
  fi

  if [[ -z "${NODES}" ]]; then
    NODES=$(query_prometheus "${PROM_URL}" "count(kube_node_info)")
    echo "  ✓ Fetched nodes: ${NODES}"
  fi

  if [[ -z "${POOLS}" ]]; then
    POOLS=$(query_prometheus "${PROM_URL}" "count(count by (label_agentpool) (kube_node_labels))")
    if [[ "${POOLS}" == "0" ]]; then
      POOLS=$(query_prometheus "${PROM_URL}" "count(count by (node_pool) (kube_node_info))")
    fi
    echo "  ✓ Fetched pools: ${POOLS}"
  fi

  if [[ -z "${PODS}" ]]; then
    PODS_TOTAL=$(query_prometheus "${PROM_URL}" "count(kube_pod_info)")
    PODS_RUNNING=$(query_prometheus "${PROM_URL}" "count(kube_pod_status_phase{phase=\"Running\"})")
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
  if [[ -z "${REGION}" ]]; then
    REGION="N/A"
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

# Read existing config or create new one
if [[ ! -f "${CONFIG_FILE}" ]]; then
  echo "Creating new config file at ${CONFIG_FILE}"
  cat > "${CONFIG_FILE}" <<EOF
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

clusters: []
EOF
fi

# Use Python to merge the new cluster into the existing config
python3 <<PYTHON_SCRIPT
import yaml
import sys

# Read existing config
with open("${CONFIG_FILE}", "r") as f:
    config = yaml.safe_load(f)

# Update Grafana settings only if provided
if "${GRAFANA_URL}" and config.get("grafana", {}).get("url") != "${GRAFANA_URL}":
    if "grafana" not in config:
        config["grafana"] = {}
    config["grafana"]["url"] = "${GRAFANA_URL}"
    if "auth" not in config["grafana"]:
        config["grafana"]["auth"] = {}
    if "${GRAFANA_USERNAME}":
        config["grafana"]["auth"]["username"] = "${GRAFANA_USERNAME}"
    if "${GRAFANA_PASSWORD}":
        config["grafana"]["auth"]["password"] = "${GRAFANA_PASSWORD}"
    if "${GRAFANA_TOKEN}":
        config["grafana"]["auth"]["token"] = "${GRAFANA_TOKEN}"

# Ensure clusters list exists
if "clusters" not in config or config["clusters"] is None:
    config["clusters"] = []

# Find if cluster already exists
cluster_exists = False
for i, cluster in enumerate(config["clusters"]):
    if cluster.get("name") == "${CLUSTER_NAME}":
        cluster_exists = True
        cluster_index = i
        print(f"  ✓ Updating existing cluster: ${CLUSTER_NAME}", file=sys.stderr)
        break

# Build new cluster config
new_cluster = {
    "name": "${CLUSTER_NAME}",
    "datasources": {
        "prometheus": {
            "url": "${PROM_URL}",
            "auth": {"type": "none", "username": "", "password": "", "token": ""},
            "tls": {"skip_verify": False}
        }
    }
}

# Add optional fields
if "${REGION}":
    new_cluster["region"] = "${REGION}"
if "${STATUS}":
    new_cluster["status"] = "${STATUS}"
if "${MONITOR}":
    new_cluster["monitor"] = "${MONITOR}"
if "${NODES}":
    new_cluster["nodes"] = int("${NODES}") if "${NODES}".isdigit() else "${NODES}"
if "${POOLS}":
    new_cluster["pools"] = int("${POOLS}") if "${POOLS}".isdigit() else "${POOLS}"
if "${PODS}":
    new_cluster["pods"] = "${PODS}"
if "${DASHBOARD}":
    new_cluster["dashboard"] = "${DASHBOARD}"

# Add Loki if provided
if "${LOKI_URL}":
    new_cluster["datasources"]["loki"] = {
        "url": "${LOKI_URL}",
        "auth": {"type": "none", "username": "", "password": "", "token": ""},
        "tls": {"skip_verify": False}
    }

# Add Tempo if provided
if "${TEMPO_URL}":
    new_cluster["datasources"]["tempo"] = {
        "url": "${TEMPO_URL}",
        "auth": {"type": "none", "username": "", "password": "", "token": ""},
        "tls": {"skip_verify": False}
    }

# Update or append cluster
if cluster_exists:
    config["clusters"][cluster_index] = new_cluster
else:
    print(f"  ✓ Adding new cluster: ${CLUSTER_NAME}", file=sys.stderr)
    config["clusters"].append(new_cluster)

# Write updated config
with open("${CONFIG_FILE}", "w") as f:
    yaml.dump(config, f, default_flow_style=False, allow_unicode=True)

print(f"  ✓ Config updated at ${CONFIG_FILE}", file=sys.stderr)
PYTHON_SCRIPT

if [[ $? -ne 0 ]]; then
  echo "ERROR: Failed to update config file" >&2
  exit 1
fi

# Run the full provisioning with the merged config
echo ""
echo "Running full provisioning with all clusters..."
python3 scripts/provision_grafana.py \
  --config "${CONFIG_FILE}" \
  ${DRY_FLAG} \
  --central-folder "${CENTRAL_FOLDER}"

echo ""
echo "✅ Additive provisioning complete!"
echo "   Config file: ${CONFIG_FILE}"
echo "   State file: state/state.json"
