---
name: class-fanout
description: "Sends a copy of the FakeCo demo's telemetry and markers to the Honeycomb teams of a training class, and runs it until teardown: load the teams' keys from a CSV, canary, switch teams on and off, check that every team gets data, alert on missing data, and remove it all. Use when asked to fan out, send the demo to students or a class, add, fix, turn on or off a class team, check the class teams, or tear the fan-out down."
---

# Class fan-out

README section "Send a copy to a class" describes the parts: `otel-fanout` and `fanout-watch` (`k8s/fanout.yaml`), the Secret
`honeycomb-fanout`, `scripts/fanout.py` (the logic) and `scripts/fanout.sh` (runs it on the Box from the orb). Read it first.

## Rules

- Which Box: scripts act on the Box chosen with `scripts/use-box.sh` (`workshop` or `workshop-2`; README, "A second Box") and print `Box: ...` first; with none chosen they stop. Ask the owner which class when it is not clear, check `scripts/use-box.sh` before the first command, and name the Box in every report. The two Boxes share nothing; their teams and keys must never be mixed.

- Every command except `status` changes the Box, and `keys` writes a Secret: run `keys`, `on`, `off` and `remove` only on the owner's word
  for that action (AGENTS.md). `status` is read-only and needs no approval.
- Keys never appear in output, files in the repository, `.amp/in/orb-backup/`, artifacts or messages. Keep the CSV in `~/fanout-private/`
  (`chmod 700`), inspect it only with the key columns masked, and delete it after `keys`.
- Main and Dogfood are never changed by this skill. `off` and `remove` stop only the copy.

## 1. Check that the code is deployed

`amp boxes exec $(scripts/use-box.sh | sed -n "s/^Box: //p") "sudo k3s kubectl -n fakeco get deploy otel-fanout fanout-watch"`. When they are
missing, the fan-out code is not on the Box yet: it needs the PR merged and `scripts/deploy-to-box.sh` (AGENTS.md, "Deploying to the Box").

## 2. Load the keys

1. Get the CSV: an attachment (`amp files get <url> -o ~/fanout-private/`) or an export of the owner's sheet. It needs a header row; the
   default columns are `Team #` (ID, letters and digits), `team url` (name), `ingest key`, `config key`. Other names: `--id-column`,
   `--name-column`, `--ingest-column`, `--config-column`.
2. Tell the owner before they create keys: the ingest key must be allowed to create datasets; the configuration key needs Manage Markers
   and Create Datasets.
3. On the owner's word: `scripts/fanout.sh keys ~/fanout-private/<file>.csv`. It checks every key with Honeycomb and changes nothing when one
   fails; fix those rows with the owner and run it again. New teams start off. Then `rm` the local CSV.

For one more team, no CSV: the owner runs `scripts/fanout.sh add <ID> <name>` in the Terminal tab (it asks for the two keys at hidden prompts, needs a
terminal, and runs the same checks as `keys`); then `on <ID>` on the owner's word. Keys never go through the thread.

## 3. Canary, then everyone

1. On the owner's word, switch on two teams, such as one student and one instructor: `scripts/fanout.sh on 1 21`.
2. After 2 to 3 minutes, `scripts/fanout.sh status`: both teams have sent ok above 0 and failed 0. Traces/logs and metrics can show up
   to about 20 minutes even when data flows (Honeycomb's `last_written_at` is coarse); `never` there is the problem.
   `marker` shows minutes since the team's newest marker; markers come with the next one in main (deploy, fault flag, story). If the owner
   wants proof now, a test marker also lands in main and Dogfood, so ask first.
3. Then `scripts/fanout.sh on` for all teams, and `status` again a few minutes later.

## 4. Alerts

`fanout-watch` sends gauges every 5 minutes (`fanout.team.*`, `service.name=fanout-watch`) to `fakeco-metrics` of the main environment
(of the Box's own Honeycomb environment: `reinvent-team-agent-ws`, team `ca` for the workshop Box), and the main collector already sends the pods' Kubernetes state there. Create these triggers on
`fakeco-metrics` with the owner's OK, sending to the Slack channel they name (Honeycomb MCP `create_recipient` / `create_trigger`):

| Trigger | Query (dataset fakeco-metrics) | Range, frequency | Fires when |
|---|---|---|---|
| Class team gets no data | `MAX(fanout.team.minutes_since_last_ok_send)` where `fanout.enabled = true`, by `team.id`, `team.name` | 10 min, 5 min | `> 10` |
| Class team rejects data | `SUM(fanout.team.sends_failed)` where `fanout.enabled = true`, by `team.id`, `team.name` | 10 min, 5 min | `> 0` |
| Class team's datasets go stale | `MAX(fanout.team.minutes_since_last_trace_write)` where `fanout.enabled = true`, by `team.id`, `team.name` | 10 min, 5 min | `> 120` |
| fanout-watch silent | `COUNT` where `service.name = fanout-watch` | 15 min, 5 min | `< 1` |
| Fan-out pods not available | `MAX(k8s.deployment.desired) - MIN(k8s.deployment.available)` where `k8s.deployment.name` in `fanout-watch`, `otel-fanout`, by `k8s.deployment.name` | 10 min, 5 min | `> 0` |

All but "fanout-watch silent" alert on "greater than", so Honeycomb's handling of "no data" does not matter; "Fan-out pods not available"
comes from the main collector, not from fanout-watch, so it still works when fanout-watch is gone. "fanout-watch silent" relies on a trigger
treating no data as 0, and catches a watcher that runs but is stuck: test it once by scaling `fanout-watch` to 0 (with the owner's OK).
`last_written_at` is coarse (a metrics dataset can show an hour while data flows), so the stale trigger uses traces only and 120 minutes.

## 5. A failing team

An alert or `status` names the team. Read the attribute `fanout.check_error` on its newest `fanout.team.*` gauges: HTTP 401 means a revoked or wrong key, 429 a
rate or quota limit. Tell the owner and offer `scripts/fanout.sh off <ID>`. After they fix the key: a CSV with that row only, `keys`, then
`on <ID>`. What a team missed while off is not sent later.

## 6. Progress tracker

Keep one row per team (ID, name, role, keys valid, data arriving, markers arriving, feed, notes) in the owner's sheet when Google Sheets is
connected, otherwise in a document artifact in the thread. Never put keys in it. Update it after `keys`, the canary, `on`, every check and
every `off`.

## 7. Teardown

On the owner's command: `scripts/fanout.sh remove` (no teams, no keys; otel-fanout drops everything), delete the three triggers and the
Slack recipient if it was made for this, and remind the owner to revoke the teams' keys in Honeycomb. Ask whether to also remove the code
(a PR that reverts it, then a deploy); without that, the next class only needs steps 2 to 4.
