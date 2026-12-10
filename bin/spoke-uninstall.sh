#!/usr/bin/env bash
# Remove the collector (Helm release k8s-monitoring in namespace monitoring) from the current Kubernetes cluster.
#
# Usage: bin/spoke-uninstall.sh [--yes]
#
# Leaves in place: the namespace, the Secret hub-push, and the CRDs alloys.collectors.grafana.com and
# podlogs.monitoring.grafana.com (Helm never deletes CRDs). Data already on the hub stays there.
# To stop the hub accepting this spoke's token, remove its block on the hub (see hub docs).
set -euo pipefail

RELEASE="k8s-monitoring"
NAMESPACE="monitoring"
HELM="${HELM:-helm}"
KUBECTL="${KUBECTL:-kubectl}"

die() { echo "spoke-uninstall: $*" >&2; exit 1; }

assume_yes=0
while [ $# -gt 0 ]; do
  case "$1" in
    --yes|-y) assume_yes=1 ;;
    -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $1 (see --help)" ;;
  esac
  shift
done

command -v "$KUBECTL" >/dev/null 2>&1 || die "kubectl not found"
command -v "$HELM" >/dev/null 2>&1 || die "helm not found"

context="$("$KUBECTL" config current-context 2>/dev/null)" || die "no current kube context"
echo "Kube context : $context"
echo "Release      : $RELEASE in namespace $NAMESPACE"

"$HELM" status "$RELEASE" --namespace "$NAMESPACE" >/dev/null 2>&1 \
  || die "release $RELEASE not found in namespace $NAMESPACE on this cluster"

if [ "$assume_yes" -ne 1 ]; then
  printf 'Uninstall the collector from this cluster? [y/N] '
  answer=""
  read -r answer || true
  case "$answer" in
    y|Y|yes|YES) ;;
    *) die "cancelled" ;;
  esac
fi

# The chart's pre-delete hook removes the Alloy instances before the Alloy Operator goes.
"$HELM" uninstall "$RELEASE" --namespace "$NAMESPACE" --wait --timeout 5m

echo "Uninstalled. Secret $NAMESPACE/hub-push is still there; delete it with:"
echo "  $KUBECTL -n $NAMESPACE delete secret hub-push"
