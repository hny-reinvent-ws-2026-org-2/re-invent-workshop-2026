# The demo on one VM (Instruqt)

A spike. The same app as on the Box (22 services, Postgres, load generators, collector, web app), on one VM with its own k3s, sending to
the Honeycomb team of the student who owns the VM. This is an alternative to the Box and its class fan-out: nothing in `k8s/`, `scripts/` or
`services/` changed, and `instruqt-vm/` only uses them.

| | Box (`k8s/`) | This VM (`instruqt-vm/`) |
| --- | --- | --- |
| Telemetry goes to | the main team, a copy to every class team through `otel-fanout` | one team, the student's, directly from the collector |
| `otel-fanout`, `fanout-watch` | yes | removed |
| Dogfood copy | optional | removed |
| Who can change what is sent | the presenter | the student: the VM is theirs |
| Honeycomb | any region | US production (`api.honeycomb.io`) |
| Demo gate (sign-in) | on | off (Instruqt's service tab only forwards the student); see below |
| Images | built in the orb, copied to the Box | built on the VM from the code on it |

## Try it on an Ubuntu 26.04 (resolute) arm64 machine, for example in OrbStack

```sh
orb create ubuntu:resolute fakeco && orb -m fakeco     # or any Ubuntu VM with systemd and 4 vCPU, 8 GB, 30 GB of disk
cd /path/to/this/repository                             # OrbStack shows your Mac's folders at the same path
HONEYCOMB_API_KEY=<an ingest key of a US team> instruqt-vm/install.sh   # as root or with sudo; add BROWSER_LOADGEN=off to skip the browsers
```

It installs packages, Docker (only to build the images), k3s, builds and imports the three images, applies the manifests and waits until every
Deployment is ready (the first run builds three images, the browser one is the slowest; I did not time it on arm64). Then open
`http://<the VM's address>:30080` (OrbStack: `http://fakeco.orb.local:30080`). Data reaches the team's datasets (one per service, and
`fakeco-metrics`) within a minute or two.

`install.sh` has these commands (`install.sh help` lists the settings):

| Command | What |
| --- | --- |
| `prepare` | Packages, Docker, k3s, images. The same for every student; safe to run again. |
| `apply` | The student's part: key, manifests, wait. Also rolls out a change of `collector/honeycomb.yaml`. |
| `build` | Rebuild the images from the code on the VM and restart the pods that use them. |
| `keys` | Set or change the key; asks for it when `HONEYCOMB_API_KEY` is not set. |
| `status` | Pods, and what the collector says about sending. |

## Stop it

`sudo instruqt-vm/stop.sh` stops k3s and every pod, so nothing is sent to Honeycomb any more, and keeps k3s from starting at boot. It runs
k3s's own `k3s-killall.sh`, because `systemctl stop k3s` alone leaves the containers running, and it checks that no k3s container is left and
that port 30080 is closed. The key, the database and the images stay on the disk. To start again with the same key and data:
`sudo systemctl enable --now k3s` (the pods take a few minutes). To delete the key too, run `k3s-uninstall.sh`, or `install.sh keys` with a
new key before stopping.

## The key

Only `apply` and `keys` read it, never `prepare` or `build`, so an image can be made once and used for every student. The ingest key must
belong to a US team and may create datasets; `HONEYCOMB_CONFIGURATION_KEY` (same environment, Manage Markers) is optional and gives the "View trace"
links. `scripts/set-honeycomb-keys.sh` checks the keys against Honeycomb, prints which environment they belong to, and refuses the real
application's (`trading-system-app`). It stores them in the Secret `honeycomb`; nothing is written to a file. A refused key does not stop the
services: they start, the collector drops the data, and `install.sh` exits 1 and says what to do.

## Markers

Markers need `HONEYCOMB_CONFIGURATION_KEY` (a configuration key of the same environment as the ingest key, with Manage Markers). Without it
none is made and nothing else is affected. With it, the student's environment gets the same markers as on the Box:

- A `deploy <git describe>` marker, like `deploy-to-box.sh` makes, when `install.sh apply` changed something (a re-run that changes nothing
  makes none) and after `install.sh build`.
- The `deploy` marker with a random build id (and a new `service.version` on every service) when the release flag `bulk_asset_positions` is
  turned on or off, and a `config` marker for every change on "Fault flags". These come from `concierge-api`.
- Story markers stay off and `FAKECO_STORY_BUILD_MARKERS` stays empty, as in `k8s/config.yaml`. Change them there, run `install.sh apply`, then
  `kubectl -n fakeco rollout restart deploy/concierge-api` (it reads them when it starts).

## Instruqt

`instruqt/` has a sample track to copy from:

- `config.yml`: one VM, `vm`, and the secret `GITHUB_TOKEN` (the repository is internal, so the VM needs a token to clone it).
- `track_scripts/setup-vm`: clones the repository to `/opt/fakeco` and runs `install.sh prepare`. The same for every student.
- `01-fakeco/setup-vm`: runs `install.sh apply`. It is in the first challenge on purpose: **runtime parameters are not there in the track
  setup of a hot start pool.** Put the student's key in the invite or embed as the runtime parameters `HONEYCOMB_API_KEY` (and
  `HONEYCOMB_CONFIGURATION_KEY`); Instruqt injects them into the setup script only, so the key never sits on the VM's disk or in its environment.
  Use a runtime *secret* parameter or a form that fills the parameter, not a value in a URL that others can read.
- `01-fakeco/assignment.md`: a service tab on port 30080 and a terminal. `check-vm` passes when the key was accepted and the pods are ready.

**Faster start.** On a VM, run `instruqt-vm/install.sh prepare` (it also needs the repository at `/opt/fakeco`), then make a custom image of
its disk and put that in `config.yml`. A student's VM then only runs `apply`: no builds, and the services need a few minutes to start.

## What a student changes

- The telemetry that leaves the VM: `instruqt-vm/collector/honeycomb.yaml`, then `install.sh apply` (restarts the collector and the node agent).
- Service code, `config.yaml` values and so on: edit, then `install.sh build` (the tag stays `:dev`, so it restarts the pods itself). Settings in
  `k8s/config.yaml` are applied by `install.sh apply`; the pods read them when they start, so restart the ones that matter.
- `kubectl` and the alias `k` (`kubectl -n fakeco`) work in new shells; the cluster is `/etc/rancher/k3s/k3s.yaml`.

The demo gate is off. To turn it on for the VM (the web pod restarts; `install.sh apply` turns it off again):
`KUBECTL=kubectl scripts/gate-users.sh add student && KUBECTL=kubectl scripts/gate-users.sh on`.

## Size

An estimate, not measured on arm64: 4 vCPU and 8 GB of memory with the browsers (the browser pod asks for 300m CPU and 768 MiB and may use 2 GiB), 2 vCPU and 4 GB with
`BROWSER_LOADGEN=off`. Disk: 30 GB, because the images exist twice (Docker and k3s) and the browser image has 2.6 GB.

## What was and was not tested

Tested, with k3s v1.34 in a container on x86-64 (Debian) and a stand-in for the Honeycomb API: the overlay renders and applies (27 Deployments, no
fan-out objects, gate off); the images build and import (with the browser image too); the services run, the browser pod runs and the collector exports traces, logs and metrics with the key and the
`fakeco-metrics` dataset header; a wrong key is refused without breaking the stack; a collector configuration change restarts the collector;
`keys`, `status` and `build` work; the deploy marker request is sent once for a change and not for a re-run that changes nothing (the stand-in
does not answer it like Honeycomb, so a real marker is not seen).

**Not tested:** Ubuntu resolute and arm64 (the images' base images are multi-arch, the Playwright browsers on arm64 are not tried here), the
k3s and Docker installs through systemd, a real Honeycomb team, Instruqt itself (the files in `instruqt/` follow its
documentation but never ran there), and Ubuntu's `docker.io` package on resolute (falls back to get.docker.com).
