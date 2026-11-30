#!/usr/bin/env bash
# Shut the demo on this VM down: stop k3s and every pod, so nothing is sent to Honeycomb any more.
#
#   stop.sh        stop the cluster now and keep it from starting again at boot
#
# `systemctl stop k3s` alone is not enough: the pods are containers that go on running (and sending) after the service stops. k3s ships
# k3s-killall.sh for this; it stops the service and kills every container. The cluster itself stays: the Secret with the Honeycomb key,
# the database and the images are not deleted. To start it again, with the same key and data:
#
#   sudo systemctl enable --now k3s      the pods come back within a few minutes and the telemetry starts again
#
# To delete the key as well, run `install.sh keys` first with the cluster up, or remove k3s completely with `k3s-uninstall.sh`.
set -euo pipefail
[ "$(id -u)" = 0 ] || exec sudo -E "$0" "$@"

KILLALL=/usr/local/bin/k3s-killall.sh
if [ ! -x "$KILLALL" ]; then
  echo "k3s is not installed here (no $KILLALL): nothing to stop."
  exit 0
fi

echo "==> stopping k3s and its containers"
systemctl disable k3s >/dev/null 2>&1 || true   # a reboot must not start the pods, and the telemetry, again
"$KILLALL"

# Check what the stop was for: no k3s container process left (Docker's own containers have another socket), and the web app's port closed.
left=$(pgrep -fc 'containerd-shim.*/run/k3s/containerd' || true)
if [ "${left:-0}" != 0 ]; then
  echo "ERROR: k3s container processes are still running: $left (pgrep -af 'containerd-shim.*/run/k3s'); they may still send telemetry." >&2
  exit 1
fi
if (exec 3<>/dev/tcp/127.0.0.1/30080) 2>/dev/null; then
  echo "ERROR: something still answers on port 30080." >&2
  exit 1
fi
echo "k3s is stopped, no pod runs and nothing is sent to Honeycomb."
echo "Start it again with: sudo systemctl enable --now k3s"
