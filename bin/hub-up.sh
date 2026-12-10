#!/usr/bin/env bash
# Install or upgrade the hub on the current kubectl context. Safe to run again at any time.
#
#   bin/hub-up.sh [--yes] [--only <release>[,<release>...]] [--env <file>]
#   bin/hub-up.sh --dry-run [--out <dir>] [--only ...] [--env <file>]
#
#   --yes        do not ask to confirm the kubectl context
#   --dry-run    contact no cluster: print every manifest (helm template + kubectl --dry-run=client) instead
#   --out DIR    with --dry-run: write one file per part into DIR instead of stdout
#   --only LIST  only these releases: victoriametrics, loki, tempo, vmalert, vmauth, grafana
#   --env FILE   settings file (default hub/hub.env)
#
# What it does: checks prerequisites, creates namespace `observability`, creates Secrets only if they are
# missing (Grafana admin password and spoke tokens come from `openssl rand`), builds ConfigMaps from
# dashboards/ and alerts/, renders the vmauth config from hub/spokes.txt, and runs `helm upgrade --install`
# for each release with pinned chart versions (--repo, no `helm repo add`).
set -euo pipefail
# shellcheck source=bin/hub-lib.sh
. "$(cd "$(dirname "$0")" && pwd)/hub-lib.sh"

usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; }

YES=false
DRY_RUN=false
OUT_DIR=""
ONLY=""
ENV_FILE="${HUB_DIR}/hub.env"

while [ $# -gt 0 ]; do
  case "$1" in
    --yes|-y) YES=true ;;
    --dry-run) DRY_RUN=true ;;
    --out) [ $# -ge 2 ] || die "--out needs a directory"; OUT_DIR="$2"; shift ;;
    --only) [ $# -ge 2 ] || die "--only needs a release list"; ONLY="$2"; shift ;;
    --env) [ $# -ge 2 ] || die "--env needs a file"; ENV_FILE="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown argument '$1'" ;;
  esac
  shift
done

if [ -n "$OUT_DIR" ] && [ "$DRY_RUN" != true ]; then
  die "--out only works with --dry-run"
fi

ONLY="$(printf '%s' "$ONLY" | tr ',' ' ')"
for r in $ONLY; do
  case " ${HUB_RELEASES} " in
    *" ${r} "*) ;;
    *) die "--only: unknown release '${r}' (one of: ${HUB_RELEASES})" ;;
  esac
done

selected() {
  [ -z "$ONLY" ] && return 0
  case " ${ONLY} " in *" $1 "*) return 0 ;; esac
  return 1
}

need_cmd helm
need_cmd kubectl
need_cmd openssl
load_hub_env "$ENV_FILE"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/hub-up.XXXXXX")"
chmod 700 "$TMP"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

mkdir -p "${TMP}/values" "${TMP}/cm" "${TMP}/secrets"
if [ -n "$OUT_DIR" ]; then
  mkdir -p "$OUT_DIR"
fi

# Local-only kubectl (no cluster contact) for building manifests.
klocal() { KUBECONFIG=/dev/null kubectl "$@"; }

# Where dry-run output goes: stdout, or one file per part under --out.
emit() {
  # emit <part-name> < manifest
  if [ -n "$OUT_DIR" ]; then
    cat > "${OUT_DIR}/$1.yaml"
  else
    printf -- '---\n# Source: hub-up %s\n' "$1"
    cat
  fi
}

apply_file() {
  # apply_file <part-name> <file>: server-side apply, or print under --dry-run (the file was already made by
  # `kubectl create --dry-run=client`; `kubectl apply --dry-run=client` would need the cluster's OpenAPI schema)
  if [ "$DRY_RUN" = true ]; then
    emit "$1" < "$2"
  else
    kubectl apply --server-side --field-manager=hub-up --force-conflicts -n "$NS" -f "$2" >/dev/null
  fi
}

sha() { openssl dgst -sha256 "$@" | sed 's/^.*= //'; }

# ---------------------------------------------------------------------------------------------------------------
# 1. Prerequisites (these contact the cluster; skipped with --dry-run)
# ---------------------------------------------------------------------------------------------------------------
preflight() {
  local ctx server minor sc_default
  ctx="$(kubectl config current-context 2>/dev/null)" || die "no current kubectl context"
  info "kubectl context: ${ctx}"
  kubectl cluster-info 2>/dev/null | head -n 1 >&2 || true
  if [ "$YES" != true ]; then
    printf 'Install the hub into namespace %s on context %s? [y/N] ' "$NS" "$ctx" >&2
    local answer=""
    read -r answer || true
    case "$answer" in y|Y|yes|YES) ;; *) die "aborted" ;; esac
  fi

  server="$(kubectl version -o json 2>/dev/null | tr -d ' \n' | sed -n 's/.*"serverVersion":{[^}]*"minor":"\([0-9]*\).*/\1/p')"
  if [ -z "$server" ]; then
    die "cannot read the Kubernetes server version (is the cluster reachable?)"
  fi
  minor="$server"
  if [ "$minor" -lt 30 ]; then
    die "Kubernetes 1.30 or newer is required (server is 1.${minor})"
  fi

  kubectl get ingressclass "$INGRESS_CLASS" >/dev/null 2>&1 \
    || die "IngressClass '${INGRESS_CLASS}' not found (kubectl get ingressclass); set INGRESS_CLASS in ${ENV_FILE}"
  kubectl get crd clusterissuers.cert-manager.io >/dev/null 2>&1 \
    || die "cert-manager is not installed (CRD clusterissuers.cert-manager.io missing)"
  kubectl get clusterissuer "$CLUSTER_ISSUER" >/dev/null 2>&1 \
    || die "ClusterIssuer '${CLUSTER_ISSUER}' not found (kubectl get clusterissuer); set CLUSTER_ISSUER in ${ENV_FILE}"

  if [ -n "$STORAGE_CLASS" ]; then
    kubectl get storageclass "$STORAGE_CLASS" >/dev/null 2>&1 \
      || die "StorageClass '${STORAGE_CLASS}' not found"
  else
    sc_default="$(kubectl get storageclass -o jsonpath='{range .items[?(@.metadata.annotations.storageclass\.kubernetes\.io/is-default-class=="true")]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)"
    [ -n "$sc_default" ] || die "no default StorageClass; set STORAGE_CLASS in ${ENV_FILE}"
    info "using default StorageClass: $(printf '%s' "$sc_default" | head -n 1)"
  fi
}

# Checks that need the namespace to exist (Secrets the user creates by hand).
preflight_user_secrets() {
  if [ "$LOKI_STORAGE" = "azure" ] && selected loki; then
    kubectl -n "$NS" get secret loki-azure-credentials >/dev/null 2>&1 \
      || die "LOKI_STORAGE=azure needs Secret loki-azure-credentials (see hub/values/loki-azure.yaml)"
  fi
  if [ "$GRAFANA_KEYCLOAK" = "true" ] && selected grafana; then
    kubectl -n "$NS" get secret grafana-oauth >/dev/null 2>&1 \
      || die "GRAFANA_KEYCLOAK=true needs Secret grafana-oauth (see hub/values/grafana-keycloak.yaml)"
  fi
}

# ---------------------------------------------------------------------------------------------------------------
# 2. Namespace and Secrets (created only when missing; values never printed or written to the repo)
# ---------------------------------------------------------------------------------------------------------------
ensure_namespace() {
  klocal create namespace "$NS" --dry-run=client -o yaml > "${TMP}/namespace.yaml"
  if [ "$DRY_RUN" = true ]; then
    emit namespace < "${TMP}/namespace.yaml"
  else
    kubectl apply --server-side --field-manager=hub-up -f "${TMP}/namespace.yaml" >/dev/null
    info "namespace ${NS} ready"
  fi
}

secret_exists() {
  kubectl -n "$NS" get secret "$1" >/dev/null 2>&1
}

# Names of the keys in an existing Secret, one per line.
secret_keys() {
  kubectl -n "$NS" get secret "$1" -o go-template='{{range $k, $v := .data}}{{$k}}{{"\n"}}{{end}}' 2>/dev/null || true
}

ensure_grafana_admin() {
  local dir="${TMP}/secrets/grafana-admin"
  if [ "$DRY_RUN" = true ]; then
    klocal create secret generic grafana-admin -n "$NS" \
      --from-literal=admin-user=admin --from-literal=admin-password=GENERATED-AT-INSTALL \
      --dry-run=client -o yaml | emit secret-grafana-admin
    return 0
  fi
  if secret_exists grafana-admin; then
    info "Secret grafana-admin exists, kept"
    return 0
  fi
  mkdir -p "$dir"
  ( umask 077; printf 'admin' > "${dir}/admin-user"; openssl rand -base64 24 | tr -d '\n' > "${dir}/admin-password" )
  kubectl -n "$NS" create secret generic grafana-admin \
    --from-file=admin-user="${dir}/admin-user" --from-file=admin-password="${dir}/admin-password" >/dev/null
  rm -rf "$dir"
  info "Secret grafana-admin created. Read the password with:"
  log "    kubectl -n ${NS} get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo"
}

ensure_vmauth_tokens() {
  local spokes n var file="${TMP}/secrets/vmauth-tokens.env" existing missing="" first=true patch
  spokes="$(list_spokes)"
  ( umask 077; : > "$file" )
  if [ "$DRY_RUN" = true ]; then
    for n in $spokes; do
      printf '%s=GENERATED-AT-INSTALL\n' "$(token_var "$n")" >> "$file"
    done
    klocal create secret generic vmauth-tokens -n "$NS" --from-env-file="$file" \
      --dry-run=client -o yaml | emit secret-vmauth-tokens
    return 0
  fi
  if ! secret_exists vmauth-tokens; then
    for n in $spokes; do
      printf '%s=%s\n' "$(token_var "$n")" "$(random_token)" >> "$file"
    done
    kubectl -n "$NS" create secret generic vmauth-tokens --from-env-file="$file" >/dev/null
    rm -f "$file"
    info "Secret vmauth-tokens created ($(printf '%s\n' "$spokes" | grep -c . || true) spoke tokens)"
    [ -n "$spokes" ] && log "    Show a spoke's install commands with: bin/add-spoke.sh <name>   (re-run is safe; it reuses the token)"
    return 0
  fi
  # Add tokens for spokes listed in hub/spokes.txt that have none yet. Existing tokens are never changed.
  existing="$(secret_keys vmauth-tokens)"
  patch="${TMP}/secrets/vmauth-tokens.patch.json"
  ( umask 077; printf '{"stringData":{' > "$patch" )
  for n in $spokes; do
    var="$(token_var "$n")"
    if ! printf '%s\n' "$existing" | grep -qx "$var"; then
      missing="${missing} ${n}"
      if [ "$first" = true ]; then first=false; else printf ',' >> "$patch"; fi
      printf '"%s":"%s"' "$var" "$(random_token)" >> "$patch"
    fi
  done
  printf '}}\n' >> "$patch"
  if [ -n "$missing" ]; then
    kubectl -n "$NS" patch secret vmauth-tokens --type merge --patch-file "$patch" >/dev/null
    info "added tokens for:${missing}. Show the spoke commands with: bin/add-spoke.sh <name>"
  else
    info "Secret vmauth-tokens has a token for every spoke"
  fi
  rm -f "$patch" "$file"
}

ensure_alertmanager_secrets() {
  # Empty on first install; add webhook URLs / SMTP password as keys (see hub/README.md). Mounted at
  # /etc/alertmanager/secrets/ in the Alertmanager pod.
  if [ "$DRY_RUN" = true ]; then
    klocal create secret generic alertmanager-secrets -n "$NS" --dry-run=client -o yaml | emit secret-alertmanager-secrets
    return 0
  fi
  if secret_exists alertmanager-secrets; then
    info "Secret alertmanager-secrets exists, kept"
  else
    kubectl -n "$NS" create secret generic alertmanager-secrets >/dev/null
    info "Secret alertmanager-secrets created (empty). Add receiver secrets to it; see hub/README.md"
  fi
}

# ---------------------------------------------------------------------------------------------------------------
# 3. ConfigMaps from the repo
# ---------------------------------------------------------------------------------------------------------------
CM_MAX_BYTES=1000000   # ConfigMaps are limited to 1 MiB; server-side apply adds no copy of the data

slug() {
  printf '%s' "$1" | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz' | sed -e 's/[^a-z0-9]\{1,\}/-/g' -e 's/^-//' -e 's/-$//'
}

file_size() { wc -c < "$1" | tr -d ' '; }

# One ConfigMap per dashboard JSON file: dashboards/<Folder Name>/<file>.json -> folder "<Folder Name>".
build_dashboard_configmaps() {
  local dir="${REPO_ROOT}/dashboards" list="${TMP}/dashboards.list" f rel folder base key name hash count=0
  : > "${TMP}/dashboard-names.txt"
  [ -d "$dir" ] || { warn "no dashboards/ directory; no dashboards installed"; return 0; }
  find "$dir" -mindepth 2 -maxdepth 2 -type f -name '*.json' | LC_ALL=C sort > "$list"
  if find "$dir" -maxdepth 1 -type f -name '*.json' | grep -q .; then
    warn "JSON files directly under dashboards/ are skipped; put them in dashboards/<Folder Name>/"
  fi
  while IFS= read -r f; do
    rel="${f#"${REPO_ROOT}"/}"
    folder="$(basename "$(dirname "$f")")"
    base="$(basename "$f")"
    key="$(printf '%s' "$base" | sed 's/[^-._a-zA-Z0-9]/_/g')"
    if [ "$(file_size "$f")" -gt "$CM_MAX_BYTES" ]; then
      die "${rel} is larger than ${CM_MAX_BYTES} bytes and cannot fit in a ConfigMap"
    fi
    hash="$(printf '%s' "$rel" | sha | cut -c1-8)"
    name="dash-$(slug "$folder")-$(slug "${base%.json}")"
    name="$(printf '%s' "$name" | cut -c1-50 | sed 's/-$//')-${hash}"
    klocal create configmap "$name" -n "$NS" --from-file="${key}=${f}" --dry-run=client -o yaml \
      | klocal label --local -f - grafana_dashboard=1 app.kubernetes.io/managed-by=hub-up \
          app.kubernetes.io/part-of=hub-dashboards -o yaml \
      | klocal annotate --local -f - "grafana_folder=${folder}" "hub/source=${rel}" -o yaml \
      > "${TMP}/cm/${name}.yaml"
    printf '%s\n' "$name" >> "${TMP}/dashboard-names.txt"
    count=$((count + 1))
  done < "$list"
  info "${count} dashboard ConfigMaps built"
}

# One ConfigMap holding every *.yml file in a directory (one key per file).
build_rules_configmap() {
  # build_rules_configmap <configmap name> <repo dir> <label>
  local name="$1" reldir="$2" part="$3" dir="${REPO_ROOT}/$2" f n=0 out="${TMP}/cm/$1.yaml"
  local files="${TMP}/$1.files"
  : > "$files"
  if [ -d "$dir" ]; then
    find "$dir" -maxdepth 1 -type f -name '*.yml' | LC_ALL=C sort > "$files"
  fi
  if [ ! -s "$files" ]; then
    warn "no rule files in ${reldir}/; ${name} gets an empty rule group file"
    printf 'groups: []\n' > "${TMP}/empty.yml"
    printf '%s\n' "${TMP}/empty.yml" > "$files"
  fi
  # Build the --from-file list in the positional parameters (no arrays: bash 3.2 + set -u).
  set --
  while IFS= read -r f; do
    set -- "$@" "--from-file=$(basename "$f")=${f}"
    n=$((n + 1))
  done < "$files"
  klocal create configmap "$name" -n "$NS" "$@" --dry-run=client -o yaml \
    | klocal label --local -f - app.kubernetes.io/managed-by=hub-up "app.kubernetes.io/part-of=${part}" -o yaml > "$out"
  if [ "$(file_size "$out")" -gt "$CM_MAX_BYTES" ]; then
    die "ConfigMap ${name} (from ${reldir}/) is larger than ${CM_MAX_BYTES} bytes; split the rules across fewer, smaller files"
  fi
  info "ConfigMap ${name}: ${n} file(s) from ${reldir}/"
}

build_alertmanager_configmap() {
  local src="${REPO_ROOT}/alerts/alertmanager.yml"
  if [ ! -f "$src" ]; then
    warn "alerts/alertmanager.yml is missing; Alertmanager gets a config that drops every alert"
    src="${TMP}/alertmanager-default.yml"
    cat > "$src" <<'EOF'
route:
  receiver: devnull
receivers:
  - name: devnull
EOF
  fi
  klocal create configmap alertmanager-config -n "$NS" --from-file="alertmanager.yaml=${src}" --dry-run=client -o yaml \
    | klocal label --local -f - app.kubernetes.io/managed-by=hub-up app.kubernetes.io/part-of=hub-alerts -o yaml \
    > "${TMP}/cm/alertmanager-config.yaml"
  AM_CONFIG_SHA="$(sha < "$src" | cut -c1-16)"
}

apply_configmaps() {
  local f
  for f in "${TMP}"/cm/*.yaml; do
    [ -e "$f" ] || continue
    apply_file "configmap-$(basename "$f" .yaml)" "$f"
  done
  if [ "$DRY_RUN" != true ]; then
    info "ConfigMaps applied (server-side)"
  fi
}

# Delete dashboard ConfigMaps whose JSON file was removed from the repo.
prune_dashboards() {
  local live n
  [ "$DRY_RUN" = true ] && return 0
  [ -f "${TMP}/dashboard-names.txt" ] || return 0
  live="$(kubectl -n "$NS" get configmap -l app.kubernetes.io/part-of=hub-dashboards -o name 2>/dev/null | sed 's#^configmap/##')"
  for n in $live; do
    if ! grep -qx "$n" "${TMP}/dashboard-names.txt"; then
      kubectl -n "$NS" delete configmap "$n" >/dev/null
      info "removed dashboard ConfigMap ${n} (file no longer in dashboards/)"
    fi
  done
}

# ---------------------------------------------------------------------------------------------------------------
# 4. Per-installation values (from hub.env) and Helm releases
# ---------------------------------------------------------------------------------------------------------------
sc_line() {
  # sc_line <indent> <key>: a storage class line, or nothing for the cluster default
  if [ -n "$STORAGE_CLASS" ]; then
    printf '%s%s: "%s"\n' "$1" "$2" "$STORAGE_CLASS"
  fi
}

write_env_values() {
  local v="${TMP}/values"

  { printf 'server:\n  persistentVolume:\n    size: "%s"\n' "$VM_STORAGE_SIZE"
    sc_line '    ' storageClassName
  } > "${v}/victoriametrics.yaml"

  { printf 'singleBinary:\n  persistence:\n    size: "%s"\n' "$LOKI_STORAGE_SIZE"
    sc_line '    ' storageClass
  } > "${v}/loki.yaml"

  { printf 'persistence:\n  size: "%s"\n' "$TEMPO_STORAGE_SIZE"
    sc_line '  ' storageClassName
  } > "${v}/tempo.yaml"

  { printf 'alertmanager:\n  podAnnotations:\n    hub/config-sha: "%s"\n  persistentVolume:\n' "${AM_CONFIG_SHA:-none}"
    printf '    enabled: true\n'
    sc_line '    ' storageClassName
  } > "${v}/vmalert.yaml"

  cat > "${v}/vmauth.yaml" <<EOF
ingress:
  ingressClassName: "${INGRESS_CLASS}"
  annotations:
    cert-manager.io/cluster-issuer: "${CLUSTER_ISSUER}"
  hosts:
    - name: "${INGEST_HOST}"
      path: ["/"]
      port: http
  tls:
    - secretName: vmauth-tls
      hosts: ["${INGEST_HOST}"]
EOF

  { cat <<EOF
ingress:
  ingressClassName: "${INGRESS_CLASS}"
  annotations:
    cert-manager.io/cluster-issuer: "${CLUSTER_ISSUER}"
  hosts: ["${GRAFANA_HOST}"]
  tls:
    - secretName: grafana-tls
      hosts: ["${GRAFANA_HOST}"]
grafana.ini:
  server:
    domain: "${GRAFANA_HOST}"
    root_url: "https://${GRAFANA_HOST}"
  plugins:
    preinstall_disabled: ${GRAFANA_PLUGINS_OFFLINE}
persistence:
  size: "${GRAFANA_STORAGE_SIZE}"
EOF
    sc_line '  ' storageClassName
    if [ "$GRAFANA_KEYCLOAK" = "true" ]; then
      printf 'env:\n  KEYCLOAK_REALM_URL: "%s"\n  KEYCLOAK_CLIENT_ID: "%s"\n' "$KEYCLOAK_REALM_URL" "$KEYCLOAK_CLIENT_ID"
    fi
  } > "${v}/grafana.yaml"

  render_vmauth_config > "${TMP}/vmauth-auth.yml"
}

release() {
  # release <name> <chart> <repo> <version> [extra helm args...]
  local name="$1" chart="$2" repo="$3" version="$4"
  shift 4
  if [ "$DRY_RUN" = true ]; then
    helm template "$name" "$chart" --repo "$repo" --version "$version" -n "$NS" \
      -f "${HUB_DIR}/values/${name}.yaml" "$@" -f "${TMP}/values/${name}.yaml" | emit "release-${name}"
  else
    info "helm upgrade --install ${name} (${chart} ${version})"
    helm upgrade --install "$name" "$chart" --repo "$repo" --version "$version" -n "$NS" \
      -f "${HUB_DIR}/values/${name}.yaml" "$@" -f "${TMP}/values/${name}.yaml" \
      --wait --timeout 15m >/dev/null
  fi
}

# ---------------------------------------------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------------------------------------------
if [ "$DRY_RUN" = true ]; then
  info "dry run: no cluster is contacted"
else
  preflight
fi

ensure_namespace
[ "$DRY_RUN" = true ] || preflight_user_secrets
if selected grafana; then ensure_grafana_admin; fi
if selected vmauth; then ensure_vmauth_tokens; fi
if selected vmalert; then ensure_alertmanager_secrets; fi

AM_CONFIG_SHA=""
if selected grafana; then build_dashboard_configmaps; fi
if selected vmalert; then
  build_rules_configmap vmalert-rules alerts/metrics hub-alerts
  build_alertmanager_configmap
fi
if selected loki; then build_rules_configmap loki-rules alerts/logs hub-alerts; fi
apply_configmaps
if selected grafana; then prune_dashboards; fi

write_env_values

if selected victoriametrics; then
  release victoriametrics victoria-metrics-single "$VM_REPO" "$VM_CHART_VERSION"
fi
if selected loki; then
  if [ "$LOKI_STORAGE" = "azure" ]; then
    release loki loki "$GC_REPO" "$LOKI_CHART_VERSION" -f "${HUB_DIR}/values/loki-azure.yaml"
  else
    release loki loki "$GC_REPO" "$LOKI_CHART_VERSION"
  fi
fi
if selected tempo; then
  release tempo tempo "$GC_REPO" "$TEMPO_CHART_VERSION"
fi
if selected vmalert; then
  release vmalert victoria-metrics-alert "$VM_REPO" "$VMALERT_CHART_VERSION"
fi
if selected vmauth; then
  release vmauth victoria-metrics-auth "$VM_REPO" "$VMAUTH_CHART_VERSION" --set-file "configRaw=${TMP}/vmauth-auth.yml"
fi
if selected grafana; then
  if [ "$GRAFANA_KEYCLOAK" = "true" ]; then
    release grafana grafana "$GC_REPO" "$GRAFANA_CHART_VERSION" -f "${HUB_DIR}/values/grafana-keycloak.yaml"
  else
    release grafana grafana "$GC_REPO" "$GRAFANA_CHART_VERSION"
  fi
fi

if [ "$DRY_RUN" = true ]; then
  if [ -n "$OUT_DIR" ]; then info "manifests written to ${OUT_DIR}"; fi
else
  info "hub is up"
  log "    Grafana: https://${GRAFANA_HOST}   (user admin; password in Secret grafana-admin)"
  log "    Ingest:  https://${INGEST_HOST}    (add a spoke: bin/add-spoke.sh <name>)"
fi
