#!/usr/bin/env bash
# Run scripts/fanout.py (the class fan-out) on the Box, from any machine with the amp CLI:
#
#   scripts/fanout.sh [--box workshop|workshop-2|namespace/box] keys teams.csv     the file is copied to the Box, read there and deleted there; delete your copy too
#   scripts/fanout.sh [--box namespace/box] add [ID [NAME]]                       one team, no CSV: asks for what is missing, the two keys at hidden prompts
#   scripts/fanout.sh [--box namespace/box] on|off [ID ...]
#   scripts/fanout.sh [--box namespace/box] status|remove
#
# The Box is the one chosen with scripts/use-box.sh, or --box. scripts/fanout.py has the details of each command.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/box-env.sh
WANT=""
if [ "${1:-}" = "--box" ]; then WANT=$2; shift 2; fi
resolve_box "$WANT"
[ $# -ge 1 ] || { sed -n '2,9p' "$0" >&2; exit 2; }
DIR=fakeco-deploy                       # under /home/user/workspace on the Box, as in deploy-to-box.sh
box() { amp boxes exec "$BOX" "$1"; }

if [ "$1" = "add" ]; then   # one team: build a private one-row CSV from prompts, then go on as `keys` (which checks the keys and deletes the copies)
  [ -t 0 ] || { echo "No terminal for the key prompts: use keys with a CSV." >&2; exit 1; }
  ID=${2:-}; NAME=${3:-}
  [ -n "$ID" ] || read -r -p "Team ID (letters and digits, up to 16): " ID
  [ -n "$NAME" ] || read -r -p "Team name (e.g. hny-workshop-reinvent26-$ID): " NAME
  read -r -s -p "Ingest key for team $ID (hidden): " ING; echo >&2
  read -r -s -p "Configuration key for team $ID (hidden): " CFG; echo >&2
  CSV=$(mktemp); chmod 600 "$CSV"; trap 'rm -f "$CSV"' EXIT
  printf 'Team #,team url,ingest key,config key\n%s,%s,%s,%s\n' "$ID" "$NAME" "$ING" "$CFG" > "$CSV"
  unset ING CFG
  set -- keys "$CSV"
fi

box "mkdir -p /home/user/workspace/$DIR/scripts"
amp boxes cp scripts/fanout.py "$BOX:$DIR/scripts/fanout.py" >/dev/null
args=("$@")
if [ "$1" = "keys" ]; then
  [ -f "${2:-}" ] || { echo "usage: scripts/fanout.sh keys teams.csv" >&2; exit 2; }
  amp boxes cp "$2" "$BOX:$DIR/fanout-keys.csv" >/dev/null
  args=(keys "/home/user/workspace/$DIR/fanout-keys.csv" "${@:3}")
fi
quoted=$(printf '%q ' "${args[@]}")
# fanout.py deletes the copied file as soon as it has read it; the rm is for when it stops before that
box "chmod 600 /home/user/workspace/$DIR/fanout-keys.csv 2>/dev/null; cd /home/user/workspace/$DIR && KUBECTL='sudo k3s kubectl' python3 scripts/fanout.py $quoted; s=\$?; rm -f /home/user/workspace/$DIR/fanout-keys.csv; exit \$s"
