#!/usr/bin/env bash
# Print the vmauth routing config for every spoke in hub/spokes.txt (placeholders only, no tokens).
# bin/hub-up.sh uses it; run it yourself to see what vmauth will get.
#
#   bin/hub-vmauth-config.sh            # print to stdout
set -euo pipefail
# shellcheck source=bin/hub-lib.sh
. "$(cd "$(dirname "$0")" && pwd)/hub-lib.sh"

case "${1:-}" in
  -h|--help) sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
  "") ;;
  *) die "unknown argument '$1'" ;;
esac
render_vmauth_config
