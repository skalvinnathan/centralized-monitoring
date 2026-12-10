#!/usr/bin/env bash
# Add a spoke (a cluster or a group of VMs) to the hub, or show the commands for one that exists.
#
#   bin/add-spoke.sh <name> [--yes] [--env <file>]
#   bin/add-spoke.sh <name> --print-only [--env <file>]
#
#   <name>        lowercase letters, digits and '-', at most 40 characters; becomes the `cluster` label
#   --yes         do not ask to confirm the kubectl context
#   --print-only  contact no cluster: add the name to hub/spokes.txt, make a token, and print the hub-side
#                 commands to run instead of running them
#   --env FILE    settings file (default hub/hub.env), read for INGEST_HOST
#
# Without --print-only it adds the name to hub/spokes.txt, stores a new token in Secret vmauth-tokens (an
# existing token is reused, so running it again only prints the commands), and re-deploys vmauth with
# `bin/hub-up.sh --only vmauth`. The token is printed on the terminal and never written to the repo.
# Commit hub/spokes.txt afterwards.
set -euo pipefail
# shellcheck source=bin/hub-lib.sh
. "$(cd "$(dirname "$0")" && pwd)/hub-lib.sh"

usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; }

NAME=""
YES=false
PRINT_ONLY=false
ENV_FILE="${HUB_DIR}/hub.env"

while [ $# -gt 0 ]; do
  case "$1" in
    --yes|-y) YES=true ;;
    --print-only) PRINT_ONLY=true ;;
    --env) [ $# -ge 2 ] || die "--env needs a file"; ENV_FILE="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    -*) usage >&2; die "unknown option '$1'" ;;
    *) [ -z "$NAME" ] || die "only one spoke name at a time"; NAME="$1" ;;
  esac
  shift
done

[ -n "$NAME" ] || { usage >&2; die "missing spoke name"; }
valid_spoke_name "$NAME" \
  || die "invalid spoke name '${NAME}': use lowercase letters, digits and '-', at most 40 characters ('hub' is reserved)"

need_cmd openssl
load_hub_env "$ENV_FILE"
VAR="$(token_var "$NAME")"

# Fails early on a broken hub/spokes.txt.
EXISTING_SPOKES="$(list_spokes)"

add_to_spokes_file() {
  if printf '%s\n' "$EXISTING_SPOKES" | grep -qx "$NAME"; then
    info "${NAME} is already in hub/spokes.txt"
    return 0
  fi
  if [ -s "$SPOKES_FILE" ] && [ -n "$(tail -c 1 "$SPOKES_FILE")" ]; then
    printf '\n' >> "$SPOKES_FILE"
  fi
  printf '%s\n' "$NAME" >> "$SPOKES_FILE"
  info "added ${NAME} to hub/spokes.txt (commit this file)"
}

TOKEN=""

if [ "$PRINT_ONLY" = true ]; then
  add_to_spokes_file
  TOKEN="$(random_token)"
  cat <<EOF

== On the hub (kubectl context of the hub cluster) ==
If ${NAME} already has a token, skip the first command and read it with:
  kubectl -n ${NS} get secret vmauth-tokens -o jsonpath='{.data.${VAR}}' | openssl base64 -d -A; echo

  kubectl -n ${NS} patch secret vmauth-tokens --type merge -p '{"stringData":{"${VAR}":"${TOKEN}"}}'
  bin/hub-up.sh --only vmauth
EOF
else
  need_cmd kubectl
  need_cmd helm
  ctx="$(kubectl config current-context 2>/dev/null)" || die "no current kubectl context"
  info "kubectl context: ${ctx}"
  if [ "$YES" != true ]; then
    printf 'Add spoke %s to the hub on context %s? [y/N] ' "$NAME" "$ctx" >&2
    answer=""
    read -r answer || true
    case "$answer" in y|Y|yes|YES) ;; *) die "aborted" ;; esac
  fi
  kubectl get namespace "$NS" >/dev/null 2>&1 || die "namespace ${NS} not found; install the hub first (bin/hub-up.sh)"

  TMP="$(mktemp -d "${TMPDIR:-/tmp}/add-spoke.XXXXXX")"
  chmod 700 "$TMP"
  trap 'rm -rf "$TMP"' EXIT

  if kubectl -n "$NS" get secret vmauth-tokens >/dev/null 2>&1; then
    TOKEN="$(kubectl -n "$NS" get secret vmauth-tokens -o "jsonpath={.data.${VAR}}" | openssl base64 -d -A)"
    if [ -n "$TOKEN" ]; then
      info "${NAME} already has a token; reusing it"
    else
      TOKEN="$(random_token)"
      ( umask 077; printf '{"stringData":{"%s":"%s"}}\n' "$VAR" "$TOKEN" > "${TMP}/patch.json" )
      kubectl -n "$NS" patch secret vmauth-tokens --type merge --patch-file "${TMP}/patch.json" >/dev/null
      info "token for ${NAME} stored in Secret vmauth-tokens"
    fi
  else
    TOKEN="$(random_token)"
    ( umask 077; printf '%s=%s\n' "$VAR" "$TOKEN" > "${TMP}/tokens.env" )
    kubectl -n "$NS" create secret generic vmauth-tokens --from-env-file="${TMP}/tokens.env" >/dev/null
    info "Secret vmauth-tokens created with the token for ${NAME}"
  fi

  add_to_spokes_file
  info "re-deploying vmauth with the new spoke list"
  "${HUB_LIB_DIR}/hub-up.sh" --only vmauth --yes --env "$ENV_FILE"
fi

cat <<EOF

== On a Kubernetes spoke (kubectl context of the spoke cluster) ==
  kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
  kubectl create secret generic hub-push -n monitoring --from-literal=token=${TOKEN} --from-literal=tenantId=${NAME}
Then install the collector with cluster name ${NAME} (see collectors/).

== On a VM spoke ==
  HUB_URL=https://${INGEST_HOST}
  HUB_TOKEN=${TOKEN}
Use cluster=${NAME} in the collector config (see collectors/).

Keep the token out of Git. To revoke: remove ${NAME} from hub/spokes.txt, run bin/hub-up.sh --only vmauth, then
  kubectl -n ${NS} patch secret vmauth-tokens --type json -p '[{"op":"remove","path":"/data/${VAR}"}]'
EOF
