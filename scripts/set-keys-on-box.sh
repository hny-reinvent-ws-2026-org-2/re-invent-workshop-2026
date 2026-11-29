#!/usr/bin/env bash
# Put the Honeycomb keys of ONE Honeycomb environment into the Secret `honeycomb` on a Box, from any machine with the amp CLI:
#
#   FAKECO_HONEYCOMB_INGEST_KEY=...  [FAKECO_HONEYCOMB_CONFIGURATION_KEY=...]  scripts/set-keys-on-box.sh [namespace/box]
#
# The default Box is $FAKECO_BOX, else honeycomb/aws-reinvent-2026-workshop-box. Run it before the first deploy (it makes the namespace; the
# deploy then leaves the Secret alone) or any time later. It copies scripts/set-honeycomb-keys.sh to the Box and runs it there, which checks
# each key with Honeycomb and refuses `trading-system-app`; the keys travel in a file (mode 600) that is deleted on the Box as soon as it is read.
# This is the one-destination setup: FAKECO_DOGFOOD_* is refused, so no copy goes anywhere else.
# FAKECO_HONEYCOMB_API_URL is optional (the region is found by asking Honeycomb). Never prints a key.
set -euo pipefail
cd "$(dirname "$0")/.."
BOX=${1:-${FAKECO_BOX:-honeycomb/aws-reinvent-2026-workshop-box}}
for v in FAKECO_DOGFOOD_INGEST_KEY FAKECO_DOGFOOD_CONFIGURATION_KEY FAKECO_DOGFOOD_API_URL; do
  [ -z "${!v:-}" ] || { echo "$v is set: this script sends to one Honeycomb environment only. Unset it." >&2; exit 1; }
done
[ -n "${FAKECO_HONEYCOMB_INGEST_KEY:-}" ] || { echo "Set FAKECO_HONEYCOMB_INGEST_KEY (and, for trace links and markers, FAKECO_HONEYCOMB_CONFIGURATION_KEY)." >&2; exit 1; }
DIR=fakeco-deploy                       # under /home/user/workspace on the Box, as in deploy-to-box.sh
box() { amp boxes exec "$BOX" "$1"; }

local_file=$(mktemp); chmod 600 "$local_file"; trap 'rm -f "$local_file"' EXIT
{
  echo "FAKECO_HONEYCOMB_INGEST_KEY=$FAKECO_HONEYCOMB_INGEST_KEY"
  echo "FAKECO_HONEYCOMB_CONFIGURATION_KEY=${FAKECO_HONEYCOMB_CONFIGURATION_KEY:-}"
  [ -z "${FAKECO_HONEYCOMB_API_URL:-}" ] || echo "FAKECO_HONEYCOMB_API_URL=$FAKECO_HONEYCOMB_API_URL"
} > "$local_file"

box "mkdir -p /home/user/workspace/$DIR/scripts && sudo k3s kubectl create namespace fakeco --dry-run=client -o yaml | sudo k3s kubectl apply -f - >/dev/null"
amp boxes cp scripts/set-honeycomb-keys.sh "$BOX:$DIR/scripts/set-honeycomb-keys.sh" >/dev/null
amp boxes cp "$local_file" "$BOX:$DIR/keys.env" >/dev/null
# set-honeycomb-keys.sh deletes keys.env once it has read it; the rm is for when it stops before that
box "chmod 600 /home/user/workspace/$DIR/keys.env; cd /home/user/workspace/$DIR && KUBECTL='sudo k3s kubectl' bash scripts/set-honeycomb-keys.sh --from-file /home/user/workspace/$DIR/keys.env; s=\$?; rm -f /home/user/workspace/$DIR/keys.env; exit \$s"
