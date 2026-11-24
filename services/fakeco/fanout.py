"""The class fan-out (README, "Send a copy to a class"): the teams of a training class get a copy of all telemetry and every marker.

scripts/fanout.py keeps the teams in the Secret `honeycomb-fanout`. Its teams.json is mounted at /etc/fakeco-fanout (FAKECO_FANOUT_FILE) in
concierge-api, which sends each marker to the teams that are on (fakeco/honeycomb.py), and in fanout-watch. Kubernetes updates the file about
a minute after the Secret changes, so it is read again on every use. The telemetry itself goes through the collector otel-fanout (k8s/fanout.yaml).

`python -m fakeco.fanout` is fanout-watch. A trigger cannot see telemetry that does not arrive, so every 5 minutes it writes one event per team
to the dataset fanout-health of the main environment, and a team that stops getting data shows up as a number that grows:
- sends_ok and sends_failed: otel-fanout's exporter counters since the last check (what Honeycomb accepted or refused);
- minutes_since_last_ok_send: since a check last saw sends_ok above 0 (or since the team was turned on, or fanout-watch started);
- minutes_since_last_write: the later of the newest service dataset and the metrics dataset, from the team's own datasets list. Honeycomb
  updates last_written_at only every 10 to 20 minutes, so it is the slow end-to-end check. NEVER, with check_error, when the list cannot be read.
Keys are never logged.
"""
import asyncio, datetime, json, logging, os, re, time

import httpx

log = logging.getLogger("fakeco.fanout")
DEFAULT_API = "https://api.honeycomb.io"
METRICS_DATASET = "fakeco-metrics"
NEVER = 10_000   # minutes: no data yet, or the datasets could not be read
_COUNTER = re.compile(r'^otelcol_exporter_(sent|send_failed|enqueue_failed)_(?:spans|log_records|metric_points)(?:_total)?\{([^}]*)\}\s+(\S+)', re.M)
_EXPORTER = re.compile(r'exporter="otlp_http/team-([A-Za-z0-9]+?)(?:-metrics)?"')


def is_metrics(dataset):
    """The metrics dataset of a team: fakeco-metrics, the dataset the exporter's header names, in older environments; newer teams keep
    OTLP metrics in a metrics dataset of their own (dataset_type "metrics", named "metrics") whatever the header says."""
    return dataset.get("slug") == METRICS_DATASET or dataset.get("dataset_type") == "metrics"


def load():
    """{"api_url": ..., "teams": [{"id", "name", "team", "environment", "ingest_key", "configuration_key", "enabled"}]}; no teams without the file."""
    try:
        with open(os.environ.get("FAKECO_FANOUT_FILE", "/etc/fakeco-fanout/teams.json")) as f:
            doc = json.load(f)
    except FileNotFoundError:
        return {"api_url": DEFAULT_API, "teams": []}
    except Exception as e:
        log.warning("cannot read the fan-out teams (%s); no fan-out", type(e).__name__)
        return {"api_url": DEFAULT_API, "teams": []}
    doc.setdefault("api_url", DEFAULT_API)
    doc.setdefault("teams", [])
    return doc


def counters(text):
    """{team id: {"ok": n, "failed": n}} from otel-fanout's Prometheus metrics, summed over traces, logs and metrics."""
    out = {}
    for kind, labels, value in _COUNTER.findall(text):
        m = _EXPORTER.search(labels)
        if m:
            c = out.setdefault(m.group(1), {"ok": 0.0, "failed": 0.0})
            c["ok" if kind == "sent" else "failed"] += float(value)
    return out


def _minutes(now, ts):
    return NEVER if ts is None else round((now - ts) / 60, 1)


async def last_writes(client, api_url, team, now):
    """(minutes since the newest service dataset was written, minutes since fakeco-metrics was), from the team's datasets list."""
    r = await client.get(api_url.rstrip("/") + "/1/datasets", headers={"X-Honeycomb-Team": team["configuration_key"]})
    r.raise_for_status()
    newest = {"traces": None, "metrics": None}
    for d in r.json():
        if not d.get("last_written_at"):
            continue
        t = datetime.datetime.fromisoformat(d["last_written_at"].replace("Z", "+00:00")).timestamp()
        k = "metrics" if is_metrics(d) else "traces"
        newest[k] = max(newest[k] or 0, t)
    return _minutes(now, newest["traces"]), _minutes(now, newest["metrics"])


async def check(state, metrics_url, client):
    """One event per team; state holds what the earlier checks saw and is updated."""
    doc, now = load(), time.time()
    prev, last_ok, was_on = state.setdefault("counters", {}), state.setdefault("last_ok", {}), state.setdefault("enabled", {})
    started = state.setdefault("started", now)
    try:
        r = await client.get(metrics_url)
        r.raise_for_status()
        cur = counters(r.text)
    except Exception as e:
        log.warning("cannot read otel-fanout's metrics (%s)", type(e).__name__)
        cur = None

    async def one(t):
        ev = {"team_id": t["id"], "name": t.get("name", ""), "team": t.get("team", ""), "enabled": bool(t.get("enabled"))}
        if cur is not None:
            c, p = cur.get(t["id"], {"ok": 0.0, "failed": 0.0}), prev.get(t["id"])
            # no earlier check, or otel-fanout restarted (its counters start again at 0): count from 0
            base = p if p and p["ok"] <= c["ok"] and p["failed"] <= c["failed"] else {"ok": 0.0, "failed": 0.0}
            ev["sends_ok"], ev["sends_failed"] = c["ok"] - base["ok"], c["failed"] - base["failed"]
            if ev["sends_ok"] > 0:
                last_ok[t["id"]] = now
        if ev["enabled"] and not was_on.get(t["id"], True):
            last_ok[t["id"]] = max(last_ok.get(t["id"], 0), now)   # just turned on: its time without sends starts now
        was_on[t["id"]] = ev["enabled"]
        if ev["enabled"]:
            ev["minutes_since_last_ok_send"] = _minutes(now, last_ok.get(t["id"], started))
            try:
                ev["minutes_since_last_trace_write"], ev["minutes_since_last_metrics_write"] = await last_writes(client, doc["api_url"], t, now)
            except Exception as e:
                ev["minutes_since_last_trace_write"] = ev["minutes_since_last_metrics_write"] = NEVER
                ev["check_error"] = f"{type(e).__name__}: {getattr(getattr(e, 'response', None), 'status_code', '')}".rstrip(": ")
            ev["minutes_since_last_write"] = max(ev["minutes_since_last_trace_write"], ev["minutes_since_last_metrics_write"])
        return ev

    events = await asyncio.gather(*(one(t) for t in doc["teams"]))
    if cur is not None:
        prev.clear()
        prev.update(cur)
    return list(events)


async def send(client, events):
    """The events to the dataset fanout-health of the main environment, with its ingest key."""
    key = os.environ.get("HONEYCOMB_INGEST_KEY", "").strip()
    if not key or not events:
        return
    stamp = datetime.datetime.now(datetime.timezone.utc).isoformat()
    api = os.environ.get("HONEYCOMB_API_URL", DEFAULT_API).rstrip("/")
    r = await client.post(api + "/1/batch/fanout-health", json=[{"time": stamp, "data": e} for e in events], headers={"X-Honeycomb-Team": key})
    r.raise_for_status()


async def watch(interval_s, metrics_url):
    state = {}
    async with httpx.AsyncClient(timeout=10) as client:
        while True:
            try:
                events = await check(state, metrics_url, client)
                await send(client, events)
                late = [e["team_id"] for e in events if e.get("minutes_since_last_ok_send", 0) > 10 or e.get("sends_failed")]
                log.info("checked %d teams (%d on); late or failing: %s", len(events), sum(e["enabled"] for e in events), ", ".join(late) or "none")
            except Exception as e:
                log.warning("check failed (%s)", type(e).__name__)
            await asyncio.sleep(interval_s)


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
    logging.getLogger("httpx").setLevel(logging.WARNING)   # one line per check, not one per request
    asyncio.run(watch(float(os.environ.get("FANOUT_WATCH_INTERVAL_S", "300")), os.environ.get("FANOUT_METRICS_URL", "http://otel-fanout:8888/metrics")))
