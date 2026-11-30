#!/usr/bin/env bash
# Sourced by the scripts that act on a Box. Which Box (and which source repository) is chosen in one place, `scripts/use-box.sh`, which writes
# .fakeco-target (not in git). A Box named on the command line wins over it. There is no default: with no choice a script stops, so no command
# goes to the wrong Box. Every script prints "Box: ..." first.
FAKECO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FAKECO_TARGET_FILE=$FAKECO_ROOT/.fakeco-target

box_name() {   # workshop | workshop-2 | namespace/box  ->  namespace/box
  case $1 in
    workshop) echo honeycomb/aws-reinvent-2026-workshop-box;;
    workshop-2) echo honeycomb/aws-reinvent-2026-class-2-box;;
    */*) echo "$1";;
    *) echo "Unknown Box '$1': use workshop, workshop-2 or namespace/box." >&2; return 1;;
  esac
}
selected() { sed -n "s/^$1=//p" "$FAKECO_TARGET_FILE" 2>/dev/null | head -1; }   # selected box | source

resolve_box() {   # resolve_box [BOX-FROM-THE-COMMAND-LINE]: sets BOX, or stops the script
  local want=${1:-$(selected box)}
  [ -n "$want" ] || { echo "No Box chosen. Run scripts/use-box.sh workshop   or   scripts/use-box.sh workshop-2   (or pass namespace/box)." >&2; exit 1; }
  BOX=$(box_name "$want") || exit 1
  echo "Box: $BOX" >&2
}
resolve_source() {   # resolve_source [URL[#ref] FROM THE COMMAND LINE]: sets SOURCE (empty = this checkout)
  SOURCE=${1:-$(selected source)}
  echo "Source: ${SOURCE:-this checkout}" >&2
}
