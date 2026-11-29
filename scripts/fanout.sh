#!/usr/bin/env bash
# Run scripts/fanout.py (the class fan-out) on the Box, from any machine with the amp CLI:
#
#   scripts/fanout.sh [--box namespace/box] keys teams.csv     the file is copied to the Box, read there and deleted there; delete your copy too
#   scripts/fanout.sh [--box namespace/box] on|off [ID ...]
#   scripts/fanout.sh [--box namespace/box] status|remove
#
# The default Box is $FAKECO_BOX, else honeycomb/aws-reinvent-2026-workshop-box. scripts/fanout.py has the details of each command.
set -euo pipefail
cd "$(dirname "$0")/.."
BOX=${FAKECO_BOX:-honeycomb/aws-reinvent-2026-workshop-box}
if [ "${1:-}" = "--box" ]; then BOX=$2; shift 2; fi
[ $# -ge 1 ] || { sed -n '2,8p' "$0" >&2; exit 2; }
DIR=fakeco-deploy                       # under /home/user/workspace on the Box, as in deploy-to-box.sh
box() { amp boxes exec "$BOX" "$1"; }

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
