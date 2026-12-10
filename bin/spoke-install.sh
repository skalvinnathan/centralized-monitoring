#!/usr/bin/env bash
# Install or upgrade the collector (grafana/k8s-monitoring 4.6.3) on the current Kubernetes cluster.
#
# Usage: bin/spoke-install.sh <cluster-name> [--platform aks] [--dry-run] [--yes] [-f extra.yaml]...
#
#   <cluster-name>   spoke name; collectors/k8s/clusters/<cluster-name>.yaml must exist
#   --platform aks   add collectors/k8s/platform-aks.yaml
#   -f FILE          extra values file, layered last (for example collectors/k8s/probes.yaml); repeatable
#   --dry-run        render with `helm template` to stdout; does not contact the cluster
#   --yes            do not ask for confirmation
#
# Values are layered in this order: common.yaml, hub.yaml, [platform-aks.yaml], clusters/<name>.yaml, -f files.
# Before installing, the Secret hub-push (keys token and tenantId) must exist in namespace monitoring; the hub's
# bin/add-spoke.sh prints the command that creates it.
set -euo pipefail

CHART_NAME="k8s-monitoring"
CHART_REPO="https://grafana.github.io/helm-charts"
CHART_VERSION="4.6.3"
RELEASE="k8s-monitoring"
NAMESPACE="monitoring"
SECRET="hub-push"
EXAMPLE_HOST="ingest.obs.example.com"
HELM="${HELM:-helm}"
KUBECTL="${KUBECTL:-kubectl}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
K8S_DIR="$ROOT/collectors/k8s"

die() { echo "spoke-install: $*" >&2; exit 1; }
usage() { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

name=""
platform=""
dry_run=0
assume_yes=0
extra_files=()

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage 0 ;;
    --dry-run) dry_run=1 ;;
    --yes|-y) assume_yes=1 ;;
    --platform)
      [ $# -ge 2 ] || die "--platform needs a value (aks)"
      platform="$2"; shift ;;
    --platform=*) platform="${1#--platform=}" ;;
    -f|--values)
      [ $# -ge 2 ] || die "$1 needs a file"
      extra_files+=("$2"); shift ;;
    -*) die "unknown option: $1 (see --help)" ;;
    *)
      [ -z "$name" ] || die "only one cluster name, got '$name' and '$1'"
      name="$1" ;;
  esac
  shift
done

[ -n "$name" ] || usage 1
name_re='^[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?$'
[[ "$name" =~ $name_re ]] || die "cluster name '$name': use lowercase letters, digits and '-', at most 40 characters"

cluster_file="$K8S_DIR/clusters/$name.yaml"
[ -f "$cluster_file" ] || die "missing $cluster_file. Create it with:  printf 'cluster:\n  name: $name\n' > collectors/k8s/clusters/$name.yaml"
grep -Eq "^[[:space:]]*name:[[:space:]]*\"?$name\"?[[:space:]]*$" "$cluster_file" \
  || die "$cluster_file does not set cluster.name: $name"

values=(-f "$K8S_DIR/common.yaml" -f "$K8S_DIR/hub.yaml")
case "$platform" in
  "") ;;
  aks) values+=(-f "$K8S_DIR/platform-aks.yaml") ;;
  *) die "unknown platform '$platform' (supported: aks)" ;;
esac
values+=(-f "$cluster_file")
if [ ${#extra_files[@]} -gt 0 ]; then
  for f in "${extra_files[@]}"; do
    [ -f "$f" ] || die "values file not found: $f"
    values+=(-f "$f")
  done
fi

if grep -q "$EXAMPLE_HOST" "$K8S_DIR/hub.yaml"; then
  if [ "$dry_run" -eq 1 ]; then
    echo "spoke-install: note: collectors/k8s/hub.yaml still points at $EXAMPLE_HOST" >&2
  else
    die "collectors/k8s/hub.yaml still points at $EXAMPLE_HOST; set the hub's INGEST_HOST there first"
  fi
fi

chart_args=("$CHART_NAME" --repo "$CHART_REPO" --version "$CHART_VERSION" --namespace "$NAMESPACE")

if [ "$dry_run" -eq 1 ]; then
  echo "spoke-install: rendering $RELEASE for cluster '$name' (no cluster contact)" >&2
  exec "$HELM" template "$RELEASE" "${chart_args[@]}" "${values[@]}"
fi

command -v "$KUBECTL" >/dev/null 2>&1 || die "kubectl not found"
command -v "$HELM" >/dev/null 2>&1 || die "helm not found"

context="$("$KUBECTL" config current-context 2>/dev/null)" || die "no current kube context"
echo "Kube context : $context"
echo "Cluster name : $name"
echo "Release      : $RELEASE in namespace $NAMESPACE, chart $CHART_NAME $CHART_VERSION"
echo "Values       : ${values[*]}" | sed "s|$ROOT/||g"

"$KUBECTL" -n "$NAMESPACE" get secret "$SECRET" >/dev/null 2>&1 \
  || die "Secret $SECRET not found in namespace $NAMESPACE. Run the command printed by bin/add-spoke.sh $name on the hub."
for key in token tenantId; do
  value="$("$KUBECTL" -n "$NAMESPACE" get secret "$SECRET" -o "jsonpath={.data.$key}")"
  [ -n "$value" ] || die "Secret $SECRET has no key '$key'; recreate it with the command from bin/add-spoke.sh"
done

if [ "$assume_yes" -ne 1 ]; then
  printf 'Install into this cluster? [y/N] '
  answer=""
  read -r answer || true
  case "$answer" in
    y|Y|yes|YES) ;;
    *) die "cancelled" ;;
  esac
fi

"$HELM" upgrade --install "$RELEASE" "${chart_args[@]}" "${values[@]}"

echo
echo "Installed. Check the collectors with:"
echo "  $KUBECTL -n $NAMESPACE get pods"
echo "  $KUBECTL -n $NAMESPACE port-forward statefulset/$RELEASE-alloy-metrics 12345   # then open http://127.0.0.1:12345"
