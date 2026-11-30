#!/usr/bin/env bash
# Add, change and remove the usernames and passwords of the demo gate (services/fakeco/gate.py). They are the Secret `web-gate` in namespace
# `fakeco`; the gate picks a change up within about a minute (the time Kubernetes needs to update the mounted Secret). No restart, no deploy.
#
#   scripts/gate-users.sh list
#   scripts/gate-users.sh add alice               makes up a password and prints it once
#   GATE_PASSWORD=... scripts/gate-users.sh add alice       uses that password (it is not on the command line, so not in `ps`)
#   scripts/gate-users.sh passwd alice            (a new password; alice is signed out)
#   scripts/gate-users.sh remove alice            (alice is signed out)
#   scripts/gate-users.sh off | on                the gate lets everyone in | asks again (sets FAKECO_GATE_ENABLED, restarts the web pod)
#
# Where it runs: on the Box chosen with scripts/use-box.sh (`amp boxes exec`), or GATE_BOX=workshop|workshop-2|namespace/box for one command.
# With KUBECTL set (for example KUBECTL=kubectl, or "sudo k3s kubectl" on the Box itself) it talks to that cluster directly instead.
# The hashing runs here, with python3 and nothing else; only hashes go to the cluster.
set -euo pipefail
cd "$(dirname "$0")/.."
NS=fakeco
SECRET=web-gate
. scripts/box-env.sh
if [ -z "${KUBECTL:-}" ]; then resolve_box "${GATE_BOX:-}"; fi

k() {   # k KUBECTL-ARGS...: kubectl in the namespace, on the Box or where KUBECTL says
  if [ -n "${KUBECTL:-}" ]; then $KUBECTL -n $NS "$@"; else amp boxes exec "$BOX" "sudo k3s kubectl -n $NS $(printf '%q ' "$@")"; fi
}
get_key() {   # get_key KEY: the decoded value in the Secret (nothing if there is none)
  k get secret $SECRET -o "jsonpath={.data.$1}" 2>/dev/null | base64 -d 2>/dev/null || true
}
b64() { base64 | tr -d '\n'; }

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-1}"; }

case "${1:-}" in
  list|add|passwd|remove) ;;
  on|off)
    k patch configmap fakeco --type merge -p "{\"data\":{\"FAKECO_GATE_ENABLED\":\"$1\"}}"
    k rollout restart deploy/web
    echo "gate $1: the web pod restarts. (The next deploy of k8s/config.yaml sets it back to the value in that file.)"
    exit 0 ;;
  -h|--help|help) usage 0 ;;
  *) usage ;;
esac

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
get_key users > "$WORK/users"
SECRET_VALUE=$(get_key secret)
OUT=$(PYTHONPATH=services python3 -m fakeco.gate users "$WORK/users" "$@")
echo "$OUT"
[ "$1" = list ] && exit 0

# the key that signs the tokens is made once; a new one would sign everyone out
[ -n "$SECRET_VALUE" ] || SECRET_VALUE=$(python3 -c 'import secrets; print(secrets.token_hex(32))')
USERS_B64=$(b64 < "$WORK/users"); SECRET_B64=$(printf '%s' "$SECRET_VALUE" | b64)
# apply from a manifest so that the Secret is made on the first call and replaced on the later ones
MANIFEST="apiVersion: v1\nkind: Secret\nmetadata:\n  name: $SECRET\n  namespace: $NS\ntype: Opaque\ndata:\n  users: $USERS_B64\n  secret: $SECRET_B64\n"
if [ -n "${KUBECTL:-}" ]; then printf "$MANIFEST" | $KUBECTL apply -f - >/dev/null
else amp boxes exec "$BOX" "printf '$MANIFEST' | sudo k3s kubectl apply -f - >/dev/null"; fi
echo "Saved in the Secret $SECRET. It reaches the gate within about a minute."
