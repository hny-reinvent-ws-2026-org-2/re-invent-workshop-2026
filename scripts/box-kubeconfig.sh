#!/usr/bin/env bash
# Points kubectl and k9s in this orb at the k3s cluster on the Amp Box:  scripts/box-kubeconfig.sh [namespace/box]
# The Box's API port is not reachable from an orb, so this starts scripts/box-k8s-proxy.py as an orb service
# (`amp orb service logs box-k8s-proxy`) and writes ~/.kube/config with a context `fakeco-box` that uses it.
# The kubeconfig has no credentials. Idempotent. One Box at a time: the Box chosen with scripts/use-box.sh (or the argument) replaces the proxy of another Box.
set -euo pipefail
cd "$(dirname "$0")/.."

. scripts/box-env.sh
resolve_box "${1:-}"
PORT=16443
CONFIG="${KUBECONFIG:-$HOME/.kube/config}"

if [ "$(cat /tmp/box-k8s-proxy.box 2>/dev/null)" != "$BOX" ] || ! curl -s -m 2 -o /dev/null "http://127.0.0.1:$PORT/version"; then
  amp orb service stop box-k8s-proxy >/dev/null 2>&1 || true
  amp orb service start box-k8s-proxy --command "$PWD/scripts/box-k8s-proxy.py --port $PORT --box $BOX"
  echo "$BOX" > /tmp/box-k8s-proxy.box
fi

mkdir -p "$(dirname "$CONFIG")"
cat > "$CONFIG" <<YAML
apiVersion: v1
kind: Config
clusters:
- name: fakeco-box
  cluster:
    server: http://127.0.0.1:$PORT
contexts:
- name: fakeco-box
  context: {cluster: fakeco-box, user: fakeco-box, namespace: fakeco}
current-context: fakeco-box
users:
- name: fakeco-box
  user: {}
YAML
for _ in $(seq 1 20); do curl -fs -m 10 -o /dev/null "http://127.0.0.1:$PORT/version" && break; sleep 1; done
echo "wrote $CONFIG; k9s uses context fakeco-box (namespace fakeco)"
