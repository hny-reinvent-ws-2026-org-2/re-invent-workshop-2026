#!/usr/bin/env bash
# Choose the Box that the other scripts act on, once:
#
#   scripts/use-box.sh                                  show the choice
#   scripts/use-box.sh workshop                         the first class's Box (honeycomb/aws-reinvent-2026-workshop-box)
#   scripts/use-box.sh workshop-2 [--source-repo URL[#ref]]   the second Box, and optionally the repository (and branch or tag) its application code comes from
#   scripts/use-box.sh namespace/box [--source-repo ...]   any other Box
#   scripts/use-box.sh --clear
#
# The choice is the file .fakeco-target in this checkout (not in git). Choosing a Box replaces the source repository too: without --source-repo
# the code comes from this checkout.
set -euo pipefail
. "$(dirname "$0")/box-env.sh"
case "${1:-}" in
  "") ;;
  --clear) rm -f "$FAKECO_TARGET_FILE"; echo "No Box chosen.";;
  -*) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 2;;
  *)
    box=$(box_name "$1"); src=""; shift
    if [ "${1:-}" = "--source-repo" ]; then src=${2:?--source-repo needs a URL}; fi
    printf 'box=%s\nsource=%s\n' "$box" "$src" > "$FAKECO_TARGET_FILE"
    "$FAKECO_ROOT/scripts/box-kubeconfig.sh" >/dev/null 2>&1 || true;;   # k9s and kubectl follow the choice; best effort
esac
if [ -f "$FAKECO_TARGET_FILE" ]; then echo "Box: $(selected box)"; echo "Source: $(selected source | sed 's/^$/this checkout/')"; else echo "No Box chosen."; fi
