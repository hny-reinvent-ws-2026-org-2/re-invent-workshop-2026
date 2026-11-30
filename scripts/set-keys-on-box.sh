#!/usr/bin/env bash
# Put the Honeycomb keys of ONE Honeycomb environment into the Secret `honeycomb` on a Box, from any machine with the amp CLI:
#
#   scripts/set-keys-on-box.sh [workshop|workshop-2|namespace/box]
#
# The Box is the one chosen with scripts/use-box.sh, or the argument. The script asks for the keys at a hidden prompt (the configuration key is
# optional: press Enter); it does not read them from the environment, so keys left in your shell for another class cannot slip in.
# For a script, pass the same names as a file instead: FAKECO_KEYS_FILE=path (NAME=value lines; the file is deleted after). Run it before the first deploy (it makes the namespace; the
# deploy then leaves the Secret alone) or any time later. It copies scripts/set-honeycomb-keys.sh to the Box and runs it there, which checks
# each key with Honeycomb and refuses `trading-system-app`; the keys travel in a file (mode 600) that is deleted on the Box as soon as it is read.
# One destination only: there is no Dogfood copy. A FAKECO_DOGFOOD_* line in the file is refused.
# FAKECO_HONEYCOMB_API_URL is optional (the region is found by asking Honeycomb). Never prints a key.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/box-env.sh
resolve_box "${1:-}"
FAKECO_HONEYCOMB_INGEST_KEY=""; FAKECO_HONEYCOMB_CONFIGURATION_KEY=""; FAKECO_HONEYCOMB_API_URL=""   # never from the environment
if [ -n "${FAKECO_KEYS_FILE:-}" ]; then
  grep -q "^FAKECO_DOGFOOD" "$FAKECO_KEYS_FILE" && { echo "$FAKECO_KEYS_FILE has FAKECO_DOGFOOD_* lines: this script sends to one Honeycomb environment only." >&2; exit 1; }
  set -a; . "$FAKECO_KEYS_FILE"; set +a; rm -f "$FAKECO_KEYS_FILE"
else
  [ -t 0 ] || { echo "No terminal for the key prompt: use FAKECO_KEYS_FILE=path." >&2; exit 1; }
  read -r -s -p "Honeycomb ingest key for $BOX: " FAKECO_HONEYCOMB_INGEST_KEY; echo >&2
  read -r -s -p "Honeycomb configuration key (optional, Enter to skip): " FAKECO_HONEYCOMB_CONFIGURATION_KEY; echo >&2
fi
[ -n "$FAKECO_HONEYCOMB_INGEST_KEY" ] || { echo "No ingest key." >&2; exit 1; }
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
