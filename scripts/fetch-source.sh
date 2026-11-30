#!/usr/bin/env bash
# Prints the directory that holds the application code (services/, web/, browser-loadgen/, k8s/, scripts/render_services.py) for a build or a deploy:
#
#   scripts/fetch-source.sh                       this checkout
#   scripts/fetch-source.sh URL[#ref]             a fresh shallow clone of URL (at the branch or tag `ref`) in .build/source
#   scripts/fetch-source.sh --reuse URL[#ref]     the clone in .build/source when it came from the same URL and ref, else a fresh one
#
# The repository must have this repository's layout (a fork or a copy of it). Only the application code comes from it: the
# scripts (deploy, keys, fan-out, gate) always come from this checkout. Needs git access to URL from where it runs.
set -euo pipefail
cd "$(dirname "$0")/.."
REUSE=0; [ "${1:-}" = "--reuse" ] && { REUSE=1; shift; }
SPEC=${1:-}
if [ -z "$SPEC" ]; then pwd; exit 0; fi
URL=${SPEC%%#*}; REF=""; [ "$URL" = "$SPEC" ] || REF=${SPEC#*#}
DIR=$PWD/.build/source
if [ "$REUSE" = 1 ] && [ "$(cat "$DIR/.fakeco-source" 2>/dev/null)" = "$SPEC" ]; then echo "$DIR"; exit 0; fi
rm -rf "$DIR"; mkdir -p .build
git clone -q --depth 1 ${REF:+--branch "$REF"} "$URL" "$DIR" >&2
for d in services web browser-loadgen k8s scripts; do
  [ -d "$DIR/$d" ] || { echo "$URL has no $d/: it must have this repository's layout." >&2; rm -rf "$DIR"; exit 1; }
done
echo "$SPEC" > "$DIR/.fakeco-source"
echo "source: $SPEC at $(git -C "$DIR" rev-parse --short HEAD)" >&2
echo "$DIR"
