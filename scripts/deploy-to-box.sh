#!/usr/bin/env bash
# Deploy the demo to the k3s cluster on an Amp Box:  scripts/deploy-to-box.sh [--source-repo URL[#ref]] [--no-images] [workshop|workshop-2|namespace/box]
# The Box and the source repository are the ones chosen with scripts/use-box.sh; the arguments win over them. There is no default Box.
# Run scripts/build-images.sh first (with the same --source-repo). Pass --no-images to apply only the manifests (nothing in services/, web/ or
# browser-loadgen/ changed). --source-repo takes the application code, k8s/ included, from another repository with this
# repository's layout (scripts/fetch-source.sh); the scripts always come from this checkout.
# Put the Honeycomb keys on a new Box before the first deploy with scripts/set-keys-on-box.sh; without keys the collector only counts what it gets.
#
# What it does on the Box: imports the three images into k3s, applies k8s/ (namespace fakeco), makes an empty Secret `honeycomb` when there
# is none (so the collector starts; scripts/set-honeycomb-keys.sh fills it), and restarts the pods so that they run the new images.
# `amp boxes exec` stops a command after 60 s, so the slow steps run in the background on the Box and this script waits for them.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/box-env.sh
IMAGES=1; WANT=""; SRCARG=""
while [ $# -gt 0 ]; do case $1 in --no-images) IMAGES=0; shift;; --source-repo) SRCARG=$2; shift 2;; *) WANT=$1; shift;; esac; done
resolve_box "$WANT"; resolve_source "$SRCARG"
SRC=$(scripts/fetch-source.sh --reuse "$SOURCE")
if [ "$IMAGES" = 1 ] && [ -f .build/images-source ] && [ "$(cat .build/images-source)" != "${SOURCE:-this checkout}" ]; then
  echo ".build/fakeco-images.tar.gz was built from '$(cat .build/images-source)', not '${SOURCE:-this checkout}': run scripts/build-images.sh again." >&2; exit 1
fi
DIR=fakeco-deploy                       # under /home/user/workspace on the Box
K="sudo k3s kubectl"
box() { amp boxes exec "$BOX" "$1"; }

python3 "$SRC/scripts/render_services.py" --check
mkdir -p .build
# k8s/ from the source repository, the scripts from here
tar czf .build/fakeco-manifests.tar.gz -C "$SRC" k8s -C "$PWD" scripts/set-honeycomb-keys.sh
box "mkdir -p /home/user/workspace/$DIR"
amp boxes cp .build/fakeco-manifests.tar.gz "$BOX:$DIR/fakeco-manifests.tar.gz"
box "cd /home/user/workspace/$DIR && rm -rf k8s scripts && tar xzf fakeco-manifests.tar.gz"

if [ "$IMAGES" = 1 ]; then
  [ -f .build/fakeco-images.tar.gz ] || { echo "run scripts/build-images.sh first" >&2; exit 1; }
  amp boxes cp .build/fakeco-images.tar.gz "$BOX:$DIR/fakeco-images.tar.gz"
  box "cd /home/user/workspace/$DIR && rm -f import.done && (nohup sh -c 'gunzip -c fakeco-images.tar.gz | sudo k3s ctr -n k8s.io images import - && rm -f fakeco-images.tar.gz && touch import.done' > import.log 2>&1 &)"
  echo "importing the images on the Box..."
  for _ in $(seq 60); do
    sleep 10
    if box "test -f /home/user/workspace/$DIR/import.done" >/dev/null 2>&1; then break; fi
    if ! box "pgrep -f 'images import' >/dev/null"; then box "cat /home/user/workspace/$DIR/import.log"; echo "the image import failed" >&2; exit 1; fi
  done
  box "test -f /home/user/workspace/$DIR/import.done" || { echo "the image import did not finish in 10 minutes" >&2; exit 1; }
fi

# on a first deploy the pods already start with the new images; a restart on top would start everything twice
DEPLOY_START=$(date +%s); DEPLOY_REV=$(git -C "$SRC" describe --always --dirty 2>/dev/null || echo unknown)
EXISTED=0; box "$K -n fakeco get deploy concierge-api >/dev/null 2>&1" && EXISTED=1
applied=$(box "cd /home/user/workspace/$DIR && $K apply -k k8s | grep -v unchanged || true"); [ -z "$applied" ] || echo "$applied"
# the collectors read their configuration when they start, and nothing else restarts them
if grep -q "configmap/otel-collector configured" <<<"$applied"; then
  box "$K -n fakeco rollout restart deploy/otel-collector ds/otel-node-agent >/dev/null"
fi
box "$K -n fakeco get secret honeycomb >/dev/null 2>&1 || KUBECTL='$K' /home/user/workspace/$DIR/scripts/set-honeycomb-keys.sh --clear"
box "$K -n fakeco get secret web-gate >/dev/null 2>&1" || echo "NOTE: no users for the demo gate yet, so nobody can sign in to the web app. Run scripts/gate-users.sh add <name>" >&2
if [ "$IMAGES" = 1 ] && [ "$EXISTED" = 1 ]; then
  box "$K -n fakeco rollout restart deploy -l fakeco/kind >/dev/null; $K -n fakeco rollout restart deploy/web deploy/loadgen deploy/browser-loadgen >/dev/null"
fi
echo "waiting for the pods..."
for _ in $(seq 60); do
  sleep 10
  not_ready=$(box "$K -n fakeco get deploy --no-headers | awk '{split(\$2, a, \"/\"); if (a[1] != a[2]) print \$1}' | tr '\n' ' '")
  if [ -z "${not_ready// /}" ]; then
    echo "all deployments are ready"; box "$K -n fakeco get pods --no-headers | awk '{print \$3}' | sort | uniq -c"
    # a "deploy" marker from the apply to now, with the configuration key that concierge-api holds; best effort
    box "$K -n fakeco exec deploy/concierge-api -- python -m fakeco.honeycomb deploy 'deploy $DEPLOY_REV' $DEPLOY_START" || echo "no deploy marker" >&2
    exit 0
  fi
done
echo "not ready after 10 minutes: $not_ready" >&2
exit 1
