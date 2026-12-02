# FakeCo Securities demo system

A fake broker that you can use as an account holder, a support agent, an operations engineer or a compliance officer. It has a responsive
React web app, a chat with a "Concierge" agent, 22 small services, queues, nightly runs, switchable faults and a load generator. Nothing in it
reaches a real trading system, bank or model provider: the money, the venue, the bank and the model are all simulated.

| Where                      | What                                                                                                                                                                                                    |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `SPEC.md`                  | The public API, the people, the chat cards and the telemetry conventions. Start here.                                                                                                                   |
| `STORIES.md`               | The stories of the demo, for the presenter: how to start each one, how to find it in Honeycomb, and why Honeycomb finds it.                                                                             |
| `services/INTERNALS.md`    | Tables, queue messages, internal routes and what each back-office process does.                                                                                                                         |
| `services/fakeco/`         | All Python code. One image; `python -m fakeco.run <service>` starts one service.                                                                                                                        |
| `services/fakeco/agents/`  | The agent loop, the tools, and `policies.py`: what the scripted model "decides".                                                                                                                        |
| `services/fakeco/model.py` | The simulated model call (tokens, latency, 429, context window). See "Model cost".                                                                                                                      |
| `services/fakeco/loadgen/` | The load generator (`README.md` there lists its settings).                                                                                                                                              |
| `browser-loadgen/`         | The browser load generator: headless Chromium, Firefox and WebKit that use the web app (Playwright).                                                                                                    |
| `web/`                     | The React app and its nginx image (`README.md` there lists routes and decisions). `services/fakeco/gate.py` is the sign-in gate in front of it.                                                                                                                       |
| `android/`                 | The native Android app (sign-in, customer home, Concierge chat, staff overviews) with the OpenTelemetry Android agent; it uses the web pod's `/api` and `/otlp`. `README.md` there lists the telemetry. |
| `k8s/`                     | Manifests (namespace `fakeco` on the Box). `services.generated.yaml` is written by `scripts/render_services.py`.                                                                                        |
| `scripts/`                 | Build, deploy, keys and local run.                                                                                                                                                                      |

## People

There are no passwords for the people: the sign-in page lists everyone; each browser tab keeps its own person, so open one tab per role. What keeps strangers out is the demo gate in front of the web app ("The demo gate" below).

- Account holders `CUS-0001` to `CUS-0060`. `CUS-0058` to `CUS-0060` are "whales": asking the Concierge to value every holding overflows the model's context window. The fault flag `bulk_asset_positions` is the fix (see "Model cost").
- Support `SUP-ava`, `SUP-ben`: customers, conversations with tool calls, replies into a customer's chat, tickets.
- Operations `OPS-kai`, `OPS-mia`: service health, queues and dead letters, stories, fault flags, the load generator, nightly runs.
- Compliance `CMP-lee`: held transfers (over $10,000, or flagged by fraud-service) and the restricted list.

## Run it on Kubernetes

Currently there is one target - the box (a second Box for another class: "A second Box" below)

| Target  | Where                                                        | Deploy                             | Namespace |
| ------- | ------------------------------------------------------------ | ---------------------------------- | --------- |
| **dev** | The Amp Box `honeycomb/aws-reinvent-2026-workshop-box` (k3s) | `scripts/deploy-to-box.sh` (below) | `fakeco`  |

TODO: set up a prod system so we can deploy repeatedly in dev then move to prod.

### dev: the Box

```sh
DOCKER="sudo docker" scripts/build-images.sh     # builds the three images into .build/
scripts/use-box.sh workshop                      # once: the Box every script below acts on (README, "A second Box")
scripts/deploy-to-box.sh                         # --no-images applies only the manifests
```

`deploy-to-box.sh` copies the images to the Box, imports them into k3s, applies `k8s/` and waits for the pods. On a 2-vCPU Box the 22
Python services take about 4 minutes to start. For another cluster: push the three images to a registry, change the image names in
`scripts/render_services.py`, `k8s/jobs.yaml` and `k8s/web.yaml`, and run `kubectl apply -k k8s`.

To look at the cluster from an orb, run `k9s` (installed by `.agents/setup`). `.agents/resume` runs `scripts/box-kubeconfig.sh`, which writes `~/.kube/config` (context `fakeco-box`, namespace `fakeco`) and starts `scripts/box-k8s-proxy.py`, an orb service that sends each API call through `amp boxes exec` because the Box's port 6443 is not reachable from an orb. Views refresh every few seconds; shell, attach and port-forward do not work.

The web Service is a NodePort on 30080. On `honeycomb/aws-reinvent-2026-workshop-box` the Box deployment `reinvent-workshop` forwards its public URL, `https://reinvent-workshop--honeycomb.onamp.dev`, to that port.

### A second Box (a separate class)

A class that must not share telemetry with another gets its own Box: its own cluster, its own Honeycomb keys, its own fan-out teams. Nothing is shared
with the first Box. You choose the Box once, and every script then acts on it and prints `Box: ...` as its first line. There is no default Box:
with none chosen a script stops.

```sh
scripts/use-box.sh workshop-2 --source-repo https://github.com/<org>/<class-2-repo>#main   # '#main' is a branch or tag; leave --source-repo out to use this checkout
scripts/use-box.sh                                  # shows the choice; `scripts/use-box.sh workshop` goes back to the first class's Box
scripts/set-keys-on-box.sh                          # asks for the ingest key (and the optional configuration key) at a hidden prompt; one Honeycomb environment, no Dogfood copy
DOCKER="sudo docker" scripts/build-images.sh
scripts/deploy-to-box.sh
scripts/gate-users.sh add <name>
scripts/fanout.sh keys teams.csv                    # the class fan-out, as in "Send a copy to a class"
```

`workshop` is `honeycomb/aws-reinvent-2026-workshop-box` and `workshop-2` is `honeycomb/aws-reinvent-2026-class-2-box`; any `namespace/box` works too. The choice
is the file `.fakeco-target` in your checkout (not in git), so it belongs to one checkout: another orb or clone starts with no choice. A Box on a
command line wins over it for that one command (`scripts/fanout.sh --box workshop status`, `scripts/deploy-to-box.sh workshop-2`). The keys of the other class
that may sit in your shell's `FAKECO_*` variables are never read by `set-keys-on-box.sh`.

- The Box has k3s (v1.36.5, Traefik and servicelb off, the kubelet eviction settings of the first Box in `/etc/rancher/k3s/config.yaml`) and the
  Box deployment `class-2` (`box-proxy/`: a TCP forwarder from the public URL to the `web` NodePort 30080; it answers 503 while the demo is not running).
  Redeploy the forwarder only when it changes: `cd box-proxy && amp boxes deploy class-2`.
- `--source-repo` (`scripts/fetch-source.sh`) takes `services/`, `web/`, `browser-loadgen/` and `k8s/` from that repository; it must have this layout.
  The scripts (deploy, keys, fan-out, gate) always come from this checkout. `build-images.sh` and `deploy-to-box.sh` use the choice of `use-box.sh`,
  and the deploy refuses images that were built from another source.
- The class fan-out (`.agents/skills/class-fanout`) works on the second Box unchanged. Its `otel-fanout` and `fanout-watch` come with `k8s/`;
  `fanout-watch` sends its gauges to the Box's own environment, so each class watches only its own teams.
- A Box that is not needed is stopped (`manage_amp` topic `boxes`, operation `stop`); its disk and the cluster are kept, and the pods come back on start.

## Honeycomb keys

This section is about dev, the Box. In prod, Pulumi writes the Secret from the ESC environment, with the same checks (`infra/README.md`).

All services, the load generator and the browser send OTLP to the `otel-collector` Deployment, and only the collector holds the ingest key.
Until a key is set, the collector counts what it gets and drops it.

The keys live in the Secret `honeycomb` in namespace `fakeco`. Do not write that Secret by hand; run this where `kubectl` reaches the cluster:

```sh
FAKECO_HONEYCOMB_INGEST_KEY=...  FAKECO_HONEYCOMB_CONFIGURATION_KEY=...  scripts/set-honeycomb-keys.sh
scripts/set-honeycomb-keys.sh --from-file keys.env    # the same names as NAME=value lines; the file is deleted after
scripts/set-honeycomb-keys.sh --clear                 # stop sending
```

- The ingest key is required. It sends traces, logs and metrics. The metrics are the CPU, memory, restarts and readiness of the pods and
  containers in `fakeco`, which the collector and its node agent read from Kubernetes (`k8s/collector.yaml`); the services send no metrics.
- The configuration key is optional and needs the "Manage Markers" permission. `concierge-api` uses it for the "View trace" links in the chat and for a marker when a story starts.
  The marker's title names the story, which tells the audience what is broken, so `FAKECO_STORY_MARKERS` in `k8s/config.yaml` is `"off"`.
  To get markers, set it to `"on"`, apply it, and run `kubectl -n fakeco rollout restart deploy/concierge-api`.
  With the same key, `deploy-to-box.sh` makes a `deploy` marker (`deploy <git describe>`, from the apply to all pods ready), and every change on
  "Fault flags" makes a `config` marker titled only "configuration change", which does not name the flag. The fix flag `bulk_asset_positions`
  (`RELEASE_FLAGS` in `services/fakeco/stories.py`) makes a `deploy` marker with a random build id when it is turned on or off (or its time limit ends),
  in place of the `config` marker, so it looks like a release and then a rollback. The build id is also the new `service.version` of every service
  (stored in the `settings` table, read every 3 s; `0.1.0` until the first change): each service's span exporter stamps it on the spans as they leave,
  so `GROUP BY service.version` shows the change. Logs and the mobile apps keep their own versions.
  The stories named in `FAKECO_STORY_BUILD_MARKERS` (`k8s/config.yaml`, empty by default) make a `deploy` marker with a random build id when they
  start, which looks like a release and does not name the story. `FAKECO_FAULT_ATTRIBUTES` (`"off"` by default) puts `app.fault.name` and
  `app.fault.active` on the span of a fault flag change.
- `FAKECO_DOGFOOD_INGEST_KEY` is optional: an ingest key of Honeycomb US Dogfood (`FAKECO_DOGFOOD_API_URL`, default `https://api-dogfood.honeycomb.io`). With it the collector
  sends everything to both places; without it, only to the first. Run the script again without it to stop the copy.
- `FAKECO_DOGFOOD_CONFIGURATION_KEY` is optional and needs `FAKECO_DOGFOOD_INGEST_KEY` of the same environment: each story marker then goes to
  Dogfood too. The "View trace" links stay on the first environment.
- `FAKECO_HONEYCOMB_API_URL` and `FAKECO_DOGFOOD_API_URL` are optional and set the two destinations, the same way as the keys (on the
  command line or in the `--from-file` file). Without `FAKECO_HONEYCOMB_API_URL` the script tries `https://api.honeycomb.io` and then
  `https://api.eu1.honeycomb.io` and uses the region that knows the keys; `FAKECO_DOGFOOD_API_URL` defaults to `https://api-dogfood.honeycomb.io`.
  The script checks each key against its endpoint and writes both endpoints into the Secret (`HONEYCOMB_API_URL`, `HONEYCOMB_DOGFOOD_API_URL`),
  where the collector and `concierge-api` read them. The collector sends only to these endpoints (nothing goes to S3 or other storage).
- The script asks Honeycomb which environment each key belongs to, prints that name, and refuses `trading-system-app` and two keys from different environments. It never prints a key.
- On the Box, kubectl is `sudo k3s kubectl`: run the script there with `KUBECTL="sudo k3s kubectl"`.

At the default load this is roughly one million events a day, plus about 400,000 from settlement-service's account reconciliations, which run while the load generator is on. Stop the load generator when nobody is looking.

## Send a copy to a class

For a training class, every student and instructor team can get its own copy of everything the first environment gets: traces, logs,
metrics and markers. Metrics go with the header `x-honeycomb-dataset: fakeco-metrics`; newer Honeycomb teams ignore it and keep them in a
metrics dataset named `metrics`. The first environment and Dogfood stay as they are. The skill `.agents/skills/class-fanout` has the
whole procedure, from the CSV to the teardown.

- The main collector also sends everything to `otel-fanout` (`k8s/fanout.yaml`), which has two exporters per team that is on: one for traces
  and logs, one for metrics with the dataset header. Each has its own queue: a team that rejects its data or does not answer is retried for
  5 minutes per batch and then dropped, and the other teams, the first environment and Dogfood go on. When `otel-fanout` is down, the main
  collector drops only its copy.
- `concierge-api` sends each marker to the first environment, Dogfood and every team that is on, all at once.
- The teams and their keys live in the Secret `honeycomb-fanout`. `scripts/fanout.py` owns it (never write it by hand), and
  `scripts/fanout.sh` runs it on the Box from any machine with the amp CLI:

  ```sh
  scripts/fanout.sh keys teams.csv     # check every team's two keys and store them; new teams start off; the copy on the Box is deleted
  scripts/fanout.sh add 25 team-name   # one team without a CSV: asks for the two keys at hidden prompts (ID and name too, when left out); same checks as keys
  scripts/fanout.sh on 1 21            # send to these teams (all teams without IDs)
  scripts/fanout.sh off 7              # stop sending to team 7 (all teams without IDs); its keys stay
  scripts/fanout.sh status             # on or off, minutes since each team's datasets were last written, sends ok and failed
  scripts/fanout.sh remove             # delete the Secret: no teams, no keys
  ```

  The CSV needs a header row with the columns `Team #` (the ID, letters and digits), `team url` (a name), `ingest key` and `config key`;
  `--id-column`, `--name-column`, `--ingest-column` and `--config-column` take other names. The ingest key must be allowed to create datasets,
  and the configuration key needs Manage Markers and Create Datasets. `keys` refuses the whole file when one key fails, when the two keys of a
  row belong to different teams, or for `trading-system-app`. `on`, `off` and `keys` restart only `otel-fanout`; `concierge-api` sees the
  change within about a minute. What a team misses while it is off is not sent later.
- `fanout-watch` turns missing data into numbers that grow. Every 5 minutes it checks each team and sends gauges (OTLP metrics,
  `service.name=fanout-watch`) to `fakeco-metrics` of the first environment, one data point per team, with the attributes `team.id`,
  `team.name`, `team.slug` and `fanout.enabled`: `fanout.team.sends_ok` and `fanout.team.sends_failed` since the last check (what Honeycomb
  accepted or refused), `fanout.team.minutes_since_last_ok_send` (since a check last saw a successful send), and
  `fanout.team.minutes_since_last_trace_write`, `..._metrics_write` and `..._write` (from the team's own datasets list; 10000 when there is
  none or the list cannot be read, with the attribute `fanout.check_error`). Honeycomb updates `last_written_at` only every 10 to 60 minutes,
  so those are a slow end-to-end check. The gauges go straight to Honeycomb, not through `otel-collector`, so the class teams do not get them.
  Each check exports once and nothing in between, so a stopped or stuck watcher sends no old values. Triggers on these gauges alert on
  "greater than" conditions, which do not depend on how a trigger treats no data.
- At the default load each team gets about 2.9 million events a day, a third of them Kubernetes metrics (read once a minute).

## The demo gate

The pages and `/api` of the web pod ask for a username and password before anything else. `/otlp/` (browser and mobile telemetry) and `/healthz`
stay open, because the apps send telemetry before anyone has signed in. The gate is a small sidecar of the `web` pod (`services/fakeco/gate.py`,
Python standard library only) that nginx asks with `auth_request`, so it works the same for a browser, the Android and iOS apps and `curl`.
Someone without a valid sign-in gets the form at `/gate/login` for a page, and `401 {"error": {"code": "gate_required"}}` for an `/api` call.

The users are lines of `username:hash` in the key `users` of the Secret `web-gate` (not in `k8s/`: an apply never overwrites it). Manage them with
`scripts/gate-users.sh`; it runs where you are (it uses `amp boxes exec` on the Box) and a change works within about a minute, with no restart:

```sh
scripts/gate-users.sh list
scripts/gate-users.sh add alice                         # makes up a password and prints it once
GATE_PASSWORD='...' scripts/gate-users.sh add bob       # or use your own (not on the command line)
scripts/gate-users.sh passwd alice                      # alice is signed out
scripts/gate-users.sh remove alice                      # alice is signed out
scripts/gate-users.sh off                               # let everyone in (and on to ask again); restarts the web pod
```

With no users, nobody gets in: after the first deploy run `scripts/gate-users.sh add <name>`. Settings are in `k8s/config.yaml`:
`FAKECO_GATE_ENABLED` (`"on"` or `"off"`) and `FAKECO_GATE_SESSION_HOURS` (`"12"`); restart the web pod after a change. To go on your own
machine, `python -m fakeco.gate users FILE add alice` edits a file and `FAKECO_GATE_USERS_FILE=FILE python -m fakeco.gate serve` uses it.

How it works, for an app: `POST /gate/login` with `{"username": "...", "password": "..."}` answers `{"token", "expires_at", "username"}` (and sets
the cookie `fakeco_gate`, which a browser sends by itself). Send the token as `X-Gate-Token: <token>` or as that cookie on every call to the web
pod. It cannot be `Authorization`: the app's own person sign-in uses `Authorization: Bearer` on `/api`. A token holds the user and an expiry and
is signed with a server secret and that user's password hash, so a new password or a removed user ends their sign-ins at once. Ten wrong
passwords in a minute from one address lock that address out for a minute. Passwords are stored as PBKDF2-SHA256 hashes. Cookies get the
`Secure` flag when the request came over https.

The browser load generator uses `http://web-internal:8081`, a second nginx port with no gate that only a ClusterIP Service reaches; nothing
outside the cluster can. The Python load generator talks to `concierge-api` directly and is not affected. Anyone who can reach `/otlp/` can
send telemetry to the collector; the gate does not change that.

### Mobile apps: recommendations

The Android app (`android/README.md`, "Demo gate") and the iOS app (`ios/README.md`, "The demo gate") do this. What we recommend, in order:

1. **Two sign-ins, in this order.** First a "Demo access" screen (username and password) that calls `POST /gate/login`; then the existing person picker. Keep them apart: the gate says who may use the demo, the person says which role it plays.
2. **Send the token in `X-Gate-Token`**, not in a cookie jar. It works the same over the Android emulator's plain `http://10.0.2.2:30080` (a `Secure` cookie would not) and needs one interceptor (OkHttp) or one `URLSession` request adapter (`ApiClient.swift`) next to the existing `Authorization: Bearer`.
3. **Keep the token, never the password.** Android Keystore (`EncryptedSharedPreferences`), iOS Keychain. Open the app straight to the person picker while the token works; when any call answers `401` with code `gate_required`, drop the token and show the gate screen again. A person's own `401` (code `unauthorized`) stays as it is.
4. **Send telemetry from the gate screen too.** `/otlp/` is open, so the app can report the sign-in screen, failed sign-ins and the time to sign in, and a tester who cannot get in is still visible in Honeycomb. Do not put the username or password in any attribute.
5. **For a workshop, make it painless:** one account per attendee made before the event (`add`, then `remove` after), or a shared account; set `FAKECO_GATE_SESSION_HOURS` to the length of the event so nobody types a password twice; and show the credentials as a QR code for a deep link such as `fakeco://gate?username=...&password=...` that fills in the gate screen (the password is only for the demo; a QR code in a slide is fine, the repository is not).
6. **Not recommended:** HTTP Basic auth (it collides with `Authorization: Bearer`), a build-time token (it expires and cannot be revoked), and any "skip the gate" switch in a release build.

## Load generator

It signs in as random account holders and chats, trades and transfers, following the flows of the telemetry generator's stories. Operations
controls it on the "Load generator" page: on/off, conversations and transactions per minute, and "auto stories" (it starts a random story
every 10 to 20 minutes). To stop it completely: `kubectl -n fakeco scale deploy/loadgen --replicas=0`.

The Deployment `browser-loadgen` adds real browsers: two headless Chromium, Firefox or WebKit visits at a time, on desktop, phone and
tablet sizes, that sign in on the web app, browse and chat with the Concierge. They make the browser telemetry (`concierge-web`) that
the API-only load generator cannot. It obeys the same on/off switch; its settings are in `browser-loadgen/README.md`. The image is
about 700 MB compressed and 2.6 GB unpacked, most of it the three browsers.

## Stories and faults

A story is a named set of fault flags with a time limit, for example `trades-service-slow`, `bank-outage-ach-returns` or `rate-limit-afternoon`. Operations
starts and stops them on the "Stories" page; "Fault flags" shows and edits the single flags. The names and effects match the stories of
`python3 -m concierge` in this repository. `STORIES.md` tells each story for the presenter: how to find it in Honeycomb and what it shows.

One flag has no story: `settlement_lot_cache_leak`. It plays out over a long time and starts on its own at every settlement cycle (every 2 h,
on the clock). Each cycle, settlement-service's Bronze-plan reconciliations slow down, one Bronze customer most of all. The pod's memory climbs
until Kubernetes OOM-kills it after about 20 minutes. It repeats every cycle until the flag is turned off (`services/INTERNALS.md`,
"Settlement cycle"). To start it at once, turn the flag on and then start a settlement run on the "Runs" page: a run started by a person opens a
cycle immediately (the load generator's own runs do not). To rehearse, set its `minutes` to 5.

New faults and the `plan` and `tax_lots` columns come from the seed, so a database seeded before them needs the reset in "Start again with fresh data".

## Model cost

No model provider is called. `services/fakeco/model.py` `create()` has the request and response shape of the Anthropic Messages API, and
`agents/policies.py` decides what the "model" answers from the message and the tool results. The agent loop, the tool calls, the specialists
and every back-end request are real. Model spans carry `app.model.simulated=true`. Token counts are computed from the real history, so a
long conversation costs more "tokens", and the whale accounts overflow the context window for real. A model call takes as long as on a real
provider: about 1 s per 25k input tokens to read the prompt, about 1.3 s for each tool result it has to reason over, then 6 ms per output
token. A normal chat turn takes 5 to 10 s; a whale's runaway valuation about 3 min (`concierge-api` gives up after 300 s, `HANG_CAP_S`).

The fault flag `bulk_asset_positions` is the fix for that runaway. While it is on, PortfolioSpecialist has `get_asset_positions` in place of
`get_asset_valuation`: one call with the asset names, an answer of only each name and its position, no daily closes. A whale's valuation then
takes 3 model calls of under 5,000 input tokens each (about 9,000 in all, 10 s) where it took hundreds of thousands and overflowed. The flag is
read on every request to `portfolio-specialist`, so it takes effect within 3 s of the change.

`create()` is the one place to put a real provider call; nothing else knows the model is scripted. That is not built: a real model also
needs real prompts and tool descriptions in place of `policies.py`.

### Which agent uses which model

Three settings in `k8s/config.yaml` (the ConfigMap `fakeco`, the same on the Box and in prod):

| Setting               | Default                                                                               | What it does                                                                                                                                                                                                                                                                                                                                       |
| --------------------- | ------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `FAKECO_MODEL_NAME`   | `claude-haiku-4-5-20251001`                                                           | The model of every agent that `FAKECO_AGENT_MODELS` does not name.                                                                                                                                                                                                                                                                                 |
| `FAKECO_AGENT_MODELS` | `Concierge=claude-sonnet-4-5-20250929,PortfolioSpecialist=claude-sonnet-4-5-20250929` | One model per agent: `Agent=model` pairs separated by commas. The agents are `Concierge`, `PortfolioSpecialist`, `TradesSpecialist`, `TransfersSpecialist`, `RebalanceSpecialist` and `TicketSpecialist`. A pod refuses to make a model call with a value that is not pairs; a misspelled agent name is not caught (that agent keeps the default). |
| `FAKECO_MODEL_SPEED`  | `1`                                                                                   | A factor on every simulated wait. `0.3` makes every chat quicker.                                                                                                                                                                                                                                                                                  |

An agent's model is what its telemetry says: the span name `chat <model>`, `gen_ai.request.model` and `gen_ai.response.model` on its
`chat` spans, `gen_ai.request.model` on its `invoke_agent` span, and the Concierge's model on the evaluation records. Honeycomb's cost estimate
uses that model's price. It also sets the latency: the family in the model id is a weight on every part of the call (`model.MODEL_WEIGHTS`:
Haiku 1, Sonnet 1.7, Opus 3, an unknown model counts as Haiku). A normal turn takes about 7 s on Haiku, 12 s on Sonnet and 21 s on Opus.

Mind the time limits when you choose a slow model for `PortfolioSpecialist`: a whale's runaway valuation takes about 1-3 min on Haiku, 2-5 min
on Sonnet and 3-8 min on Opus. The Concierge waits 270 s for a specialist (`SPECIALIST_LIMIT_S`) and `concierge-api` 300 s (`HANG_CAP_S`); past
that the customer sees "The Concierge could not answer", and the specialist's run goes on to the overflow anyway (see STORIES.md).

To change it on the Box without a deploy (the agents read the settings when they start):

```sh
sudo k3s kubectl -n fakeco patch configmap fakeco --type merge -p '{"data":{"FAKECO_AGENT_MODELS":"Concierge=claude-opus-4-1-20250805"}}'
sudo k3s kubectl -n fakeco rollout restart deploy -l fakeco/kind=agent
```

Put the same value in `k8s/config.yaml`, or the next `deploy-to-box.sh` (or `pulumi up` in prod) puts the file's value back.

## Run it on one machine

```sh
cd services
python3 -m venv .venv && .venv/bin/pip install -r requirements.txt
docker run -d --name fakeco-pg -e POSTGRES_USER=fakeco -e POSTGRES_PASSWORD=fakeco -e POSTGRES_DB=fakeco -p 5432:5432 postgres:16-alpine
FAKECO_LOCAL=1 .venv/bin/python -m fakeco.seed
../scripts/run-local.sh                  # every service; WITH_LOADGEN=1 adds the load generator; the API is on 127.0.0.1:9000
cd ../web && npm install && API_TARGET=http://127.0.0.1:9000 npm run dev
```

With `FAKECO_LOCAL=1` nothing is exported unless `FAKECO_EXPORT=1` is also set.

## Checks

```sh
cd services
FAKECO_LOCAL=1 .venv/bin/python -m pytest tests -q            # load generator, rebalance plan, manifests; no network
FAKECO_LOCAL=1 .venv/bin/python scripts/backoffice_check.py   # 16 end-to-end cases; needs the local services running
cd ../web && npm run build
```

## Dependency updates

Dependabot (`.github/dependabot.yml`) opens update PRs every week for pip, npm, Gradle, the Dockerfiles and GitHub Actions; CI checks each one.

- Minor and patch updates come as one PR per ecosystem. Each major upgrade comes as its own PR, except Kotlin, AGP and the OpenTelemetry
  Android agent, which move together in one PR.
- Python and Node majors in the Dockerfiles are not proposed: CI uses the same versions, so change both by hand.
- Security alerts get a PR as soon as they appear when "Dependabot security updates" is on in the repository settings.
  Fix critical and high alerts within a few days; leave moderate and low for the weekly PRs. Dismiss an alert in GitHub, with the reason,
  when the vulnerable code does not run here.
- Nothing merges itself. Review and merge each PR by hand, then build and deploy again.

## Start again with fresh data

```sh
kubectl -n fakeco scale deploy/loadgen deploy/browser-loadgen --replicas=0
kubectl -n fakeco wait --for=delete pod -l 'app in (loadgen, browser-loadgen)' --timeout=60s
kubectl -n fakeco exec deploy/concierge-api -- python -m fakeco.seed --reset
kubectl -n fakeco scale deploy/loadgen deploy/browser-loadgen --replicas=1
```

The reset drops and refills every table in about a second. The services keep running; requests in that second fail, and everyone must sign in again.

## Go back to the workshop starting point

The tag `reinvent-2026-baseline` marks the code as it was at the start of the workshop. To put your copy back to that state:

```sh
git fetch --tags origin
git switch -c my-baseline reinvent-2026-baseline   # a new branch at the tag
```

To throw away your changes on the current branch instead, run `git reset --hard reinvent-2026-baseline`. This deletes uncommitted work.
Build and deploy again afterwards.

## Change something

- A new service: add it to `SERVICES` in `services/fakeco/config.py`, then run `python3 scripts/render_services.py`.
- A new chat answer or tool: `services/fakeco/agents/policies.py`, `tools.py` and `cards.py`; the card types are in `SPEC.md` section 3.3.
- A new story: `services/fakeco/stories.py`.
- After a change, build and deploy again. The deploy restarts every pod.
