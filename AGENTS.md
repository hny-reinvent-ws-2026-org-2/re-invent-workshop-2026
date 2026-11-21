# Agent guidance

## Deploying to the Box

The dev target is the Amp Box `honeycomb/aws-reinvent-2026-workshop-box` (k3s, namespace `fakeco`). Public URL: `https://reinvent-workshop--honeycomb.onamp.dev`. The README section "Run it on Kubernetes" has the details. Deploy only when the user asks; it changes a shared system.

1. Be on the latest `main`: `git pull --rebase origin main`.
2. Make sure the Docker daemon runs: `.agents/resume` (idempotent; the orb has Docker installed but the daemon is not started on wake).
3. Build the three images (services, web, browser-loadgen) into `.build/fakeco-images.tar.gz`: `scripts/build-images.sh`. The first build takes several minutes, mostly the Playwright browsers in `browser-loadgen`.
4. Deploy: `scripts/deploy-to-box.sh` (add `--no-images` when only `k8s/` changed). It uploads the images (about 750 MB), imports them into k3s, applies `k8s/`, restarts the pods, waits for all deployments, and makes a `deploy` marker in Honeycomb.

`deploy-to-box.sh` runs for 5 to 15 minutes, longer than a single tool call waits. Start it in the background and poll the log:

```sh
(nohup scripts/deploy-to-box.sh > /tmp/deploy.log 2>&1 &); tail -f /tmp/deploy.log
```

It is done when the log prints `all deployments are ready`. Check `amp boxes exec honeycomb/aws-reinvent-2026-workshop-box "sudo k3s kubectl -n fakeco get pods"` for the pod state. Check Box status with `manage_amp` topic `boxes`, operation `list`; the Box must not be stopped.

Do not write the Secret `honeycomb` by hand; `scripts/set-honeycomb-keys.sh` owns it.

## Orbs

`.agents/setup` installs the toolchains and `.agents/resume` starts Docker. Before merging a Dependabot PR, build every Dockerfile it can affect (`services/`, `web/`, `browser-loadgen/`), not only run the tests.
