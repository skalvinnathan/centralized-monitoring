#!/usr/bin/env bash
# Uninstall the hub's Helm releases. Data (PVCs), Secrets and the namespace are kept, so bin/hub-up.sh brings
# the hub back with its metrics, logs, traces, Grafana users and spoke tokens.
#
#   bin/hub-down.sh [--yes]            uninstall the releases, keep data
#   bin/hub-down.sh --purge            also delete namespace observability: ALL data, Secrets and spoke tokens.
#                                      Asks you to type the namespace name; --yes does not skip that.
set -euo pipefail
# shellcheck source=bin/hub-lib.sh
. "$(cd "$(dirname "$0")" && pwd)/hub-lib.sh"

usage() { sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; }

YES=false
PURGE=false
while [ $# -gt 0 ]; do
  case "$1" in
    --yes|-y) YES=true ;;
    --purge) PURGE=true ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown argument '$1'" ;;
  esac
  shift
done

need_cmd kubectl
need_cmd helm

ctx="$(kubectl config current-context 2>/dev/null)" || die "no current kubectl context"
info "kubectl context: ${ctx}"
if [ "$YES" != true ]; then
  printf 'Uninstall the hub releases from namespace %s on context %s? [y/N] ' "$NS" "$ctx" >&2
  answer=""
  read -r answer || true
  case "$answer" in y|Y|yes|YES) ;; *) die "aborted" ;; esac
fi

if [ "$PURGE" = true ]; then
  printf 'PURGE deletes every PVC (all metrics, logs, traces, Grafana users), every Secret (spoke tokens) and\n' >&2
  printf 'the namespace. This cannot be undone. Type the namespace name (%s) to confirm: ' "$NS" >&2
  confirm=""
  read -r confirm || true
  [ "$confirm" = "$NS" ] || die "not confirmed; nothing deleted"
fi

# Reverse install order: stop the front door first.
reversed=""
for r in $HUB_RELEASES; do reversed="${r} ${reversed}"; done
for r in $reversed; do
  if helm status "$r" -n "$NS" >/dev/null 2>&1; then
    info "helm uninstall ${r}"
    helm uninstall "$r" -n "$NS" --wait >/dev/null
  else
    info "${r} is not installed"
  fi
done

if [ "$PURGE" = true ]; then
  info "deleting namespace ${NS} (PVCs, Secrets, ConfigMaps)"
  kubectl delete namespace "$NS" --wait=true
  info "purged. Released PersistentVolumes may remain if their StorageClass uses reclaimPolicy Retain:"
  log "    kubectl get pv | grep ${NS}/"
else
  info "releases removed. Kept: namespace ${NS}, PVCs, Secrets, ConfigMaps:"
  kubectl -n "$NS" get pvc 2>/dev/null || true
fi
