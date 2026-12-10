#!/usr/bin/env bash
# Shared helpers for bin/hub-up.sh, bin/hub-down.sh, bin/add-spoke.sh and bin/hub-vmauth-config.sh.
# Sourced, not run. Works on bash 3.2 (macOS) and bash 5.

HUB_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${HUB_LIB_DIR}/.." && pwd)"
HUB_DIR="${REPO_ROOT}/hub"
SPOKES_FILE="${HUB_DIR}/spokes.txt"
NS="observability"

# Pinned charts (docs/interfaces.md, "Versions").
VM_REPO="https://victoriametrics.github.io/helm-charts"
GC_REPO="https://grafana-community.github.io/helm-charts"
VM_CHART_VERSION="0.53.0"        # victoria-metrics-single
VMAUTH_CHART_VERSION="0.48.0"    # victoria-metrics-auth
VMALERT_CHART_VERSION="0.55.0"   # victoria-metrics-alert (latest on 2026-12-10)
LOKI_CHART_VERSION="21.6.6"
TEMPO_CHART_VERSION="3.2.1"
GRAFANA_CHART_VERSION="14.8.0"

# Release order for install; uninstall runs it backwards.
HUB_RELEASES="victoriametrics loki tempo vmalert vmauth grafana"

HUB_ENV_KEYS="INGEST_HOST GRAFANA_HOST INGRESS_CLASS CLUSTER_ISSUER STORAGE_CLASS VM_STORAGE_SIZE LOKI_STORAGE_SIZE
TEMPO_STORAGE_SIZE GRAFANA_STORAGE_SIZE LOKI_STORAGE GRAFANA_KEYCLOAK KEYCLOAK_REALM_URL KEYCLOAK_CLIENT_ID
GRAFANA_PLUGINS_OFFLINE"

log()  { printf '%s\n' "$*" >&2; }
info() { printf '==> %s\n' "$*" >&2; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "'$1' is required but not on PATH"
}

trim() {
  # trim leading/trailing whitespace of $1
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# Read KEY=value lines without executing the file. Unknown keys are an error (typos are caught).
load_hub_env() {
  local file="$1" line key value known k lineno=0
  [ -f "$file" ] || die "missing ${file}; copy hub/hub.env.example to hub/hub.env and edit it"
  # defaults
  STORAGE_CLASS=""
  VM_STORAGE_SIZE="200Gi"; LOKI_STORAGE_SIZE="200Gi"; TEMPO_STORAGE_SIZE="100Gi"; GRAFANA_STORAGE_SIZE="10Gi"
  LOKI_STORAGE="filesystem"; GRAFANA_KEYCLOAK="false"; KEYCLOAK_REALM_URL=""; KEYCLOAK_CLIENT_ID="grafana"
  GRAFANA_PLUGINS_OFFLINE="false"
  INGEST_HOST=""; GRAFANA_HOST=""; INGRESS_CLASS=""; CLUSTER_ISSUER=""
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line="${line%%#*}"
    line="$(trim "$line")"
    [ -z "$line" ] && continue
    case "$line" in
      *=*) ;;
      *) die "${file}:${lineno}: expected KEY=value" ;;
    esac
    key="$(trim "${line%%=*}")"
    value="$(trim "${line#*=}")"
    value="${value#\"}"; value="${value%\"}"
    value="${value#\'}"; value="${value%\'}"
    known=no
    for k in $HUB_ENV_KEYS; do
      if [ "$k" = "$key" ]; then known=yes; fi
    done
    [ "$known" = yes ] || die "${file}:${lineno}: unknown setting '${key}'"
    printf -v "$key" '%s' "$value"
  done < "$file"
  validate_hub_env
}

is_hostname() {
  printf '%s' "$1" | grep -Eq '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)+$'
}
is_k8s_name() {
  printf '%s' "$1" | grep -Eq '^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$'
}
is_quantity() {
  printf '%s' "$1" | grep -Eq '^[0-9]+(Mi|Gi|Ti)$'
}
is_bool() {
  [ "$1" = "true" ] || [ "$1" = "false" ]
}

validate_hub_env() {
  is_hostname "$INGEST_HOST"   || die "INGEST_HOST '${INGEST_HOST}' is not a valid lowercase hostname"
  is_hostname "$GRAFANA_HOST"  || die "GRAFANA_HOST '${GRAFANA_HOST}' is not a valid lowercase hostname"
  is_k8s_name "$INGRESS_CLASS" || die "INGRESS_CLASS '${INGRESS_CLASS}' is not a valid name"
  is_k8s_name "$CLUSTER_ISSUER" || die "CLUSTER_ISSUER '${CLUSTER_ISSUER}' is not a valid name"
  if [ -n "$STORAGE_CLASS" ]; then
    is_k8s_name "$STORAGE_CLASS" || die "STORAGE_CLASS '${STORAGE_CLASS}' is not a valid name"
  fi
  is_quantity "$VM_STORAGE_SIZE"      || die "VM_STORAGE_SIZE '${VM_STORAGE_SIZE}' must look like 200Gi"
  is_quantity "$LOKI_STORAGE_SIZE"    || die "LOKI_STORAGE_SIZE '${LOKI_STORAGE_SIZE}' must look like 200Gi"
  is_quantity "$TEMPO_STORAGE_SIZE"   || die "TEMPO_STORAGE_SIZE '${TEMPO_STORAGE_SIZE}' must look like 100Gi"
  is_quantity "$GRAFANA_STORAGE_SIZE" || die "GRAFANA_STORAGE_SIZE '${GRAFANA_STORAGE_SIZE}' must look like 10Gi"
  case "$LOKI_STORAGE" in
    filesystem|azure) ;;
    *) die "LOKI_STORAGE must be 'filesystem' or 'azure', not '${LOKI_STORAGE}'" ;;
  esac
  is_bool "$GRAFANA_KEYCLOAK"        || die "GRAFANA_KEYCLOAK must be true or false"
  is_bool "$GRAFANA_PLUGINS_OFFLINE" || die "GRAFANA_PLUGINS_OFFLINE must be true or false"
  if [ "$GRAFANA_KEYCLOAK" = "true" ]; then
    printf '%s' "$KEYCLOAK_REALM_URL" | grep -Eq '^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~-]+)*$' \
      || die "KEYCLOAK_REALM_URL must look like https://sso.example.com/realms/<realm> when GRAFANA_KEYCLOAK=true"
    printf '%s' "$KEYCLOAK_CLIENT_ID" | grep -Eq '^[A-Za-z0-9._-]+$' \
      || die "KEYCLOAK_CLIENT_ID '${KEYCLOAK_CLIENT_ID}' has unexpected characters"
  fi
}

# Spoke names (docs/interfaces.md): lowercase letters, digits and '-', at most 40 characters.
# "hub" is reserved: hub components carry cluster="hub".
valid_spoke_name() {
  local n="$1"
  [ -n "$n" ] || return 1
  [ "${#n}" -le 40 ] || return 1
  [ "$n" != "hub" ] || return 1
  printf '%s' "$n" | grep -Eq '^[a-z0-9-]+$'
}

# TOKEN_<NAME>: uppercase, '-' -> '_'. Unique because '_' is not allowed in spoke names.
token_var() {
  printf 'TOKEN_%s' "$(printf '%s' "$1" | tr 'abcdefghijklmnopqrstuvwxyz-' 'ABCDEFGHIJKLMNOPQRSTUVWXYZ_')"
}

# Print the spoke names from hub/spokes.txt, one per line, validated and de-duplicated.
list_spokes() {
  local line n seen="" lineno=0
  [ -f "$SPOKES_FILE" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    line="${line%%#*}"
    n="$(trim "$line")"
    [ -z "$n" ] && continue
    valid_spoke_name "$n" || die "${SPOKES_FILE}:${lineno}: invalid spoke name '${n}' (lowercase letters, digits, '-', max 40, not 'hub')"
    case " ${seen} " in
      *" ${n} "*) die "${SPOKES_FILE}:${lineno}: duplicate spoke name '${n}'" ;;
    esac
    seen="${seen} ${n}"
    printf '%s\n' "$n"
  done < "$SPOKES_FILE"
}

# The vmauth auth config for every spoke in hub/spokes.txt. Contains placeholders only, never a token.
# Routes are exactly docs/interfaces.md "Ingest paths".
render_vmauth_config() {
  local spokes n var count=0
  spokes="$(list_spokes)"
  cat <<'EOF'
# Generated by bin/hub-vmauth-config.sh from hub/spokes.txt. Do not edit; edit hub/spokes.txt.
# %{TOKEN_<NAME>} is filled by vmauth from the environment (Secret vmauth-tokens).
EOF
  if [ -z "$spokes" ]; then
    printf 'users: []\n'
  else
    printf 'users:\n'
    for n in $spokes; do
      var="$(token_var "$n")"
      count=$((count + 1))
      cat <<EOF
  - name: ${n}
    bearer_token: "%{${var}}"
    max_concurrent_requests: 50
    url_map:
      # metrics; cluster=<spoke> is enforced, so a spoke cannot write as another one
      - src_paths: ["/api/v1/write"]
        url_prefix: "http://victoriametrics.observability.svc:8428/?extra_label=cluster=${n}"
      - src_paths: ["/loki/api/v1/push", "/otlp/v1/logs"]
        url_prefix: "http://loki.observability.svc:3100/"
      # OTLP over HTTP: /otlp/v1/traces -> tempo:4318/v1/traces
      - src_paths: ["/otlp/v1/traces"]
        drop_src_path_prefix_parts: 1
        url_prefix: "http://tempo.observability.svc:4318/"
EOF
    done
  fi
  cat <<'EOF'
# No token: health only, for external uptime checks.
unauthorized_user:
  url_map:
    - src_paths: ["/health"]
      url_prefix: "http://victoriametrics.observability.svc:8428/"
EOF
}

random_token() {
  openssl rand -hex 32
}
