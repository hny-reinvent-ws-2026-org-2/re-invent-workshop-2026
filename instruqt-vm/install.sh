#!/usr/bin/env bash
# The whole demo on one VM, for Instruqt (README.md in this folder): k3s, the three images, the services, and a collector that sends to the
# student's own Honeycomb team. Nothing in ../k8s, ../scripts or the services is changed; this folder only uses them.
#
#   install.sh [all]      prepare, then apply (the default)
#   install.sh prepare    the slow part, the same for every student: packages, Docker, k3s, build and import the images. Run it once on a
#                         VM you turn into an image, or in the track's setup script. It does nothing for what is already there.
#   install.sh apply      the quick part, one student's: Honeycomb key, services, wait until everything runs.
#                         Also the way to roll out a change of instruqt-vm/collector/honeycomb.yaml.
#   install.sh build      build the images again from the code on this VM and restart the pods that use them (after a code change)
#   install.sh keys       set or change the Honeycomb key (asks for it when HONEYCOMB_API_KEY is not set)
#   install.sh status     pods, and what the collector says about sending
#
# Settings, all optional except the key (environment variables):
#   HONEYCOMB_API_KEY            an ingest key of a Honeycomb US team (api.honeycomb.io) that may create datasets. The student's own.
#   HONEYCOMB_CONFIGURATION_KEY  for "View trace" links and markers: a configuration key of the same environment (Manage Markers).
#   BROWSER_LOADGEN=off          no headless browsers: saves 2.6 GB of image, the longest build, and about 1 GB of memory (and the browser telemetry)
#   HONEYCOMB_API_URL            https://api.honeycomb.io (US production) unless you set another Honeycomb API, for example the EU one or a test server
#   K3S_VERSION                  for example v1.34.1+k3s1; the default is the "stable" channel of k3s
# Without a key the services run and the collector only counts what it gets; run `install.sh keys` or `apply` with the key later.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
NS=fakeco
HONEYCOMB_URL=${HONEYCOMB_API_URL:-https://api.honeycomb.io}   # US production; the student's key must belong to a team there
BROWSER_LOADGEN=${BROWSER_LOADGEN:-on}
IMAGES=(fakeco-services:dev fakeco-web:dev)
[ "$BROWSER_LOADGEN" = off ] || IMAGES+=(fakeco-browser-loadgen:dev)

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
kc() { k3s kubectl "$@"; }
[ -d "$ROOT/k8s" ] && [ -d "$ROOT/services" ] || die "this folder must stay inside a checkout of the repository (no k8s/ and services/ next to it)"
[ "$(id -u)" = 0 ] || exec sudo -E "$0" "$@"
export DEBIAN_FRONTEND=noninteractive

check_os() {
  # shellcheck disable=SC1091
  . /etc/os-release
  [ "${ID:-}" = ubuntu ] || echo "NOTE: made for Ubuntu (resolute, arm64); this is ${PRETTY_NAME:-unknown} on $(uname -m). Going on." >&2
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q '^Status: active'; then
    echo "WARNING: ufw is active. It blocks the pods' traffic and the node agent's calls to the kubelet (10250); run 'ufw disable'." >&2
  fi
}

install_packages() {
  log "packages"
  apt-get update -qq
  apt-get install -y -qq ca-certificates curl python3 git >/dev/null
}

ensure_docker() {   # only to build the images; the cluster runs on k3s's own containerd
  docker info >/dev/null 2>&1 && return
  if ! command -v docker >/dev/null; then
    log "Docker"
    apt-get install -y -qq docker.io >/dev/null || { curl -fsSL https://get.docker.com | sh; }
  fi
  systemctl enable --now docker >/dev/null 2>&1 || true
  for _ in $(seq 30); do docker info >/dev/null 2>&1 && return; sleep 1; done
  die "the Docker daemon does not answer"
}

install_k3s() {
  if command -v k3s >/dev/null; then return; fi
  log "k3s"
  # Traefik, the service load balancer and the metrics server are not used: the web Service is a NodePort and the collector reads the kubelet itself.
  curl -sfL https://get.k3s.io | INSTALL_K3S_CHANNEL="${K3S_CHANNEL:-stable}" INSTALL_K3S_VERSION="${K3S_VERSION:-}" \
    INSTALL_K3S_EXEC="server --write-kubeconfig-mode 644 --disable traefik --disable servicelb --disable metrics-server" sh -
}

wait_node() {
  log "waiting for the node"
  for _ in $(seq 120); do kc get nodes 2>/dev/null | grep -q ' Ready' && return; sleep 2; done
  die "the k3s node is not Ready after 4 minutes (journalctl -u k3s)"
}

shell_setup() {   # kubectl for every login shell and for later bash sessions
  cat > /etc/profile.d/fakeco.sh <<'EOF'
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
alias k='kubectl -n fakeco'
EOF
  grep -q fakeco.sh /etc/bash.bashrc 2>/dev/null || echo '[ -f /etc/profile.d/fakeco.sh ] && . /etc/profile.d/fakeco.sh' >> /etc/bash.bashrc
}

images_present() {
  local have img; have=$(k3s ctr -n k8s.io images ls -q 2>/dev/null || true)
  for img in "${IMAGES[@]}"; do grep -qF "/$img" <<<"$have" || return 1; done
}

build_images() {
  ensure_docker
  cd "$ROOT"
  log "building the images (the first time takes several minutes; the browser image is the slowest)"
  docker build -q -t fakeco-services:dev services
  docker build -q -t fakeco-web:dev web
  [ "$BROWSER_LOADGEN" = off ] || docker build -q -t fakeco-browser-loadgen:dev browser-loadgen
  log "importing the images into k3s"
  docker save "${IMAGES[@]}" | k3s ctr -n k8s.io images import - >/dev/null
  images_present || { k3s ctr -n k8s.io images ls -q >&2; die "the images are not in k3s under the names fakeco-*:dev after the import"; }
}

prepare() {
  check_os
  install_packages
  install_k3s
  wait_node
  shell_setup
  if images_present; then echo "images: already in k3s"; else build_images; fi
}

set_keys() {   # set_keys [--clear]: scripts/set-honeycomb-keys.sh, which checks the key against Honeycomb and refuses the real application's environment
  KUBECTL="k3s kubectl" FAKECO_HONEYCOMB_API_URL=$HONEYCOMB_URL \
    FAKECO_HONEYCOMB_INGEST_KEY="${HONEYCOMB_API_KEY:-}" FAKECO_HONEYCOMB_CONFIGURATION_KEY="${HONEYCOMB_CONFIGURATION_KEY:-}" \
    "$ROOT/scripts/set-honeycomb-keys.sh" "$@"
}

overlay() {   # the directory to apply: this folder, or with BROWSER_LOADGEN=off a copy of it that runs no browser pods
  [ "$BROWSER_LOADGEN" = off ] || { echo "$HERE"; return; }
  local dir; dir=$(mktemp -d)
  cat > "$dir/kustomization.yaml" <<YAML
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - $(realpath --relative-to="$dir" "$HERE")
patches:
  - patch: |-
      apiVersion: apps/v1
      kind: Deployment
      metadata: {name: browser-loadgen}
      spec: {replicas: 0}
YAML
  echo "$dir"
}

deploy_marker() {   # deploy_marker START-EPOCH: a "deploy" marker in the student's Honeycomb environment, like scripts/deploy-to-box.sh makes; best effort, only with a configuration key
  local rev; rev=$(git -C "$ROOT" describe --always --dirty 2>/dev/null || date +%Y-%m-%d-%H%M)
  kc -n $NS exec deploy/concierge-api -- python -m fakeco.honeycomb deploy "deploy $rev" "$1" || echo "no deploy marker" >&2
}

ensure_namespace() { kc create namespace $NS --dry-run=client -o yaml | kc apply -f - >/dev/null; }

wait_ready() {
  log "waiting for the pods (the 22 services take a few minutes)"
  local waiting=""
  for i in $(seq 120); do   # 20 minutes
    waiting=$(kc -n $NS get deploy --no-headers | awk '{split($2, a, "/"); if (a[1] != a[2]) print $1}' | tr '\n' ' ')
    kc -n $NS wait --for=condition=complete job/seed --timeout=1s >/dev/null 2>&1 || waiting="$waiting seed-job"
    [ -z "${waiting// /}" ] && { echo "all deployments are ready"; return 0; }
    [ $((i % 6)) = 0 ] && echo "  not ready yet: $waiting"
    sleep 10
  done
  echo "not ready after 20 minutes: $waiting" >&2
  return 1
}

apply() {
  check_os
  command -v k3s >/dev/null || die "k3s is not installed here: run install.sh prepare first"
  wait_node
  images_present || die "the images are not in k3s: run install.sh prepare (or build) first"
  ensure_namespace
  local started; started=$(date +%s)

  # the Secret first: the collector's pods cannot start without it
  local key_failed=0 existed=0
  kc -n $NS get deploy otel-collector >/dev/null 2>&1 && existed=1
  if [ -n "${HONEYCOMB_API_KEY:-}" ]; then
    log "Honeycomb key"
    set_keys || key_failed=1
  fi
  # without any Secret the collector's pod cannot start; an empty one makes it count and drop what it gets
  if ! kc -n $NS get secret honeycomb >/dev/null 2>&1; then
    [ -n "${HONEYCOMB_API_KEY:-}" ] || echo "WARNING: no HONEYCOMB_API_KEY, so the collector drops what it gets until you run 'install.sh keys'." >&2
    set_keys --clear >/dev/null
  fi

  log "services"
  local dir applied; dir=$(overlay)
  applied=$(kc apply -k "$dir" | grep -v ' unchanged$' || true); echo "$applied"
  [ "$dir" = "$HERE" ] || rm -rf "$dir"
  # the collectors read their configuration when they start, and nothing else restarts them
  if [ "$existed" = 1 ] && grep -q 'configmap/otel-collector configured' <<<"$applied"; then
    kc -n $NS rollout restart deploy/otel-collector ds/otel-node-agent >/dev/null
    kc -n $NS rollout status deploy/otel-collector --timeout=120s
  fi

  local rc=0; wait_ready || rc=1
  # a marker when something was applied (the namespace line is there on every run)
  if [ "$rc" = 0 ] && grep -v '^namespace/' <<<"$applied" | grep -q .; then deploy_marker "$started"; fi
  summary
  if [ "$key_failed" = 1 ]; then
    echo "The Honeycomb key was refused (message above): nothing is sent yet. Run 'install.sh keys' with a working key." >&2
    rc=1
  fi
  return $rc
}

summary() {
  local ip; ip=$(hostname -I 2>/dev/null | awk '{print $1}')
  log "FakeCo is on this VM"
  echo "  web app:      http://${ip:-<this VM>}:30080   (the Instruqt service tab: port 30080)"
  echo "  cluster:      kubectl -n $NS get pods      (alias k; open a new shell, or: . /etc/profile.d/fakeco.sh)"
  echo "  collector:    $HERE/collector/honeycomb.yaml, then: $HERE/install.sh apply"
  echo "  sending:      $HERE/install.sh status"
}

status() {
  kc -n $NS get pods
  echo; echo "Honeycomb Secret: collector configuration = $(kc -n $NS get secret honeycomb -o jsonpath='{.data.COLLECTOR_CONFIG}' 2>/dev/null | base64 -d || echo none)"
  echo "The collector's warnings and errors (none is good):"
  kc -n $NS logs deploy/otel-collector --tail=200 2>&1 | grep -Ei 'warn|error|fail|denied|unauthor' | tail -10 || true
}

rebuild() {
  command -v k3s >/dev/null || die "k3s is not installed here: run install.sh prepare first"
  build_images
  # the tag stays :dev, so only a restart makes the pods run the new image
  if kc -n $NS get deploy concierge-api >/dev/null 2>&1; then
    local started; started=$(date +%s)
    log "restarting the pods"
    kc -n $NS rollout restart deploy -l fakeco/kind >/dev/null
    kc -n $NS rollout restart deploy/web deploy/loadgen >/dev/null
    [ "$BROWSER_LOADGEN" = off ] || kc -n $NS rollout restart deploy/browser-loadgen >/dev/null
    wait_ready && deploy_marker "$started"
  fi
}

keys() {
  command -v k3s >/dev/null || die "k3s is not installed here: run install.sh prepare first"
  if [ -z "${HONEYCOMB_API_KEY:-}" ]; then
    read -rsp "Honeycomb ingest key (US, api.honeycomb.io; typing is hidden): " HONEYCOMB_API_KEY; echo
    export HONEYCOMB_API_KEY
  fi
  ensure_namespace
  set_keys
}

case "${1:-all}" in
  all) prepare; apply ;;
  prepare) prepare ;;
  apply) apply ;;
  build) rebuild ;;
  keys) keys ;;
  status) status ;;
  *) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 1 ;;
esac
