#!/usr/bin/env bash
# Build the three images (fakeco-services:dev, fakeco-web:dev, fakeco-browser-loadgen:dev) and save them to .build/fakeco-images.tar.gz,
# for a cluster without a registry (scripts/deploy-to-box.sh imports that file into k3s).
#   scripts/build-images.sh [--source-repo URL[#ref]]     the code of another repository (scripts/fetch-source.sh); default: this checkout
# DOCKER="sudo docker" when your user may not use the Docker socket. Default source: the one chosen with scripts/use-box.sh, else this checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
DOCKER=${DOCKER:-docker}
. scripts/box-env.sh
SRCARG=""
while [ $# -gt 0 ]; do case $1 in --source-repo) SRCARG=$2; shift 2;; *) echo "unknown argument $1" >&2; exit 2;; esac; done
resolve_source "$SRCARG"
SRC=$(scripts/fetch-source.sh "$SOURCE")
python3 "$SRC/scripts/render_services.py"
$DOCKER build -q -t fakeco-services:dev "$SRC/services"
$DOCKER build -q -t fakeco-web:dev "$SRC/web"
$DOCKER build -q -t fakeco-browser-loadgen:dev "$SRC/browser-loadgen"
mkdir -p .build
echo "${SOURCE:-this checkout}" > .build/images-source   # scripts/deploy-to-box.sh refuses to deploy other manifests with these images
$DOCKER save fakeco-services:dev fakeco-web:dev fakeco-browser-loadgen:dev | gzip -1 > .build/fakeco-images.tar.gz
ls -lh .build/fakeco-images.tar.gz
