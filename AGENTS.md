# Agent guidance

## Working with the owner

- Plain and direct. Do not narrate mid-task; message only for a blocker or a decision the owner must make.
- Final report: short summary plus evidence (commands run, test results, screenshots for UI changes).
- Approval first for: merging any PR, changing Honeycomb keys or Secrets, and anything that touches the Box (restart, stop, `kubectl` writes), including deploys.
- Deliver work as a branch and a PR against `main`. Never push to `main`.

## Verifying

Run the CI checks for the area you changed (`.github/workflows/ci.yml`; commands are in the orb notes: pytest in `services`, `npm run build` in `web`, `./gradlew testDebugUnitTest` in `android`). When any service code changes, also `docker build` the affected image (`.agents/resume` first). Report the results.

## Code and docs

- Update `SPEC.md`, `README.md` or `services/INTERNALS.md` when behavior or the API changes.
- Do not hand-edit `k8s/services.generated.yaml`; run `scripts/render_services.py`.
- Never commit `.build/` or secrets.

## Deploying to the Box

The dev target is the Amp Box `honeycomb/aws-reinvent-2026-workshop-box` (k3s, namespace `fakeco`). Public URL: `https://reinvent-workshop--honeycomb.onamp.dev`. The README section "Run it on Kubernetes" has the details. Deploy only when the user asks; it changes a shared system.

There are two Boxes, each a separate class with its own Honeycomb keys: `workshop` (`honeycomb/aws-reinvent-2026-workshop-box`) and `workshop-2` (`honeycomb/aws-reinvent-2026-class-2-box`, URL `https://class-2--honeycomb.onamp.dev`). Scripts act on the Box chosen with `scripts/use-box.sh` (README, "A second Box"), and print `Box: ...` first. Choose the Box the user names, never guess it, and put the Box in every report. Never run a script against one Box when the task is about the other.

0. `scripts/use-box.sh <workshop|workshop-2>` if no Box is chosen yet.
1. Be on the latest `main`: `git pull --rebase origin main`.
2. Make sure the Docker daemon runs: `.agents/resume` (idempotent; the orb has Docker installed but the daemon is not started on wake).
3. Build the three images (services, web, browser-loadgen) into `.build/fakeco-images.tar.gz`: `scripts/build-images.sh`. The first build takes several minutes, mostly the Playwright browsers in `browser-loadgen`.
4. Deploy: `scripts/deploy-to-box.sh` (add `--no-images` when only `k8s/` changed). It uploads the images (about 750 MB), imports them into k3s, applies `k8s/`, restarts the pods, waits for all deployments, and makes a `deploy` marker in Honeycomb.

`deploy-to-box.sh` runs for 5 to 15 minutes, longer than a single tool call waits. Start it in the background and poll the log:

```sh
(nohup scripts/deploy-to-box.sh > /tmp/deploy.log 2>&1 &); tail -f /tmp/deploy.log
```

It is done when the log prints `all deployments are ready`. Then report: pods ready, the public URL responds, the Honeycomb `deploy` marker exists, and any pod restarts (flag them). Check `amp boxes exec honeycomb/aws-reinvent-2026-workshop-box "sudo k3s kubectl -n fakeco get pods"` for the pod state. Check Box status with `manage_amp` topic `boxes`, operation `list`; the Box must not be stopped.

Do not write the Secret `honeycomb` by hand; `scripts/set-honeycomb-keys.sh` owns it.

## Orbs

`.agents/setup` installs the toolchains and `.agents/resume` starts Docker.

## Dependabot PRs

Build every Dockerfile the PR can affect (`services/`, `web/`, `browser-loadgen/`) and run the tests. Report the results and wait for the owner's OK before merging each PR.
