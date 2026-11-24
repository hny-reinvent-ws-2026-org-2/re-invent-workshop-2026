#!/usr/bin/env python3
"""The class fan-out (README, "Send a copy to a class"): a copy of every trace, log, metric and marker to the Honeycomb teams of a training class.

Run it where kubectl reaches the cluster (KUBECTL, default kubectl; on the Box "sudo k3s kubectl"). scripts/fanout.sh runs it on the Box from
any machine with the amp CLI. Python standard library only.

  fanout.py keys FILE.csv    check every team's two keys and store them in the Secret honeycomb-fanout. New teams start off, teams already
                             there keep their state (a fixed key: `keys` with that row, then `on ID`). The file is deleted once it is read.
  fanout.py on [ID ...]      send to these teams; all teams without an ID. What they missed while off is not sent later.
  fanout.py off [ID ...]     stop sending to these teams; all teams without an ID. Their keys stay.
  fanout.py status           each team: on or off, minutes since its datasets were last written and since its newest marker, sends ok and
                             failed since otel-fanout started
  fanout.py remove           delete the Secret: no teams and no keys left (teardown)

The CSV has a header row; --id-column, --name-column, --ingest-column and --config-column pick the columns by name (defaults: "Team #",
"team url", "ingest key", "config key"). An ID is letters and digits, such as 7 or i1. Rows without keys are skipped.
`keys` asks Honeycomb (/1/auth) about every key and changes nothing when one fails: the ingest key must be an ingest key that may create
datasets, the configuration key a configuration key with Manage Markers and Create Datasets (fanout-watch lists the datasets), both of the same
team and environment, not trading-system-app, and no team twice. `on`, `off` and `keys` restart only otel-fanout; concierge-api reads the
change within about a minute. The script never prints a key.
"""
import argparse, base64, concurrent.futures, csv, datetime, json, os, re, shlex, subprocess, sys, tempfile, time, urllib.error, urllib.request

NS, SECRET, DEPLOY = "fakeco", "honeycomb-fanout", "otel-fanout"
FORBIDDEN = "trading-system-app"
DEFAULT_API = "https://api.honeycomb.io"
ID = re.compile(r"^[A-Za-z0-9]{1,16}$")
METRICS_DATASET = "fakeco-metrics"


def is_metrics(dataset):
    """The metrics dataset of a team: fakeco-metrics, the dataset the exporter's header names, in older environments; newer teams keep
    OTLP metrics in a metrics dataset of their own (dataset_type "metrics", named "metrics") whatever the header says."""
    return dataset.get("slug") == METRICS_DATASET or dataset.get("dataset_type") == "metrics"


def kubectl(*args, stdin=None, check=True):
    cmd = shlex.split(os.environ.get("KUBECTL", "kubectl")) + ["-n", NS, *args]
    done = subprocess.run(cmd, input=stdin, capture_output=True, text=True)
    if check and done.returncode != 0:
        sys.exit(f"kubectl {' '.join(args[:3])} failed: {done.stderr.strip()}")
    return done


def read_doc():
    done = kubectl("get", "secret", SECRET, "-o", "json", check=False)
    if done.returncode != 0:
        if "NotFound" in done.stderr:
            return {"api_url": DEFAULT_API, "teams": []}
        sys.exit(f"cannot read the Secret {SECRET}: {done.stderr.strip()}")
    data = json.loads(done.stdout).get("data", {})
    return json.loads(base64.b64decode(data["teams.json"])) if "teams.json" in data else {"api_url": DEFAULT_API, "teams": []}


def render_config(doc):
    """otel-fanout's config over base.yaml (k8s/fanout.yaml): two exporters per team that is on, the second for metrics (Honeycomb puts them
    in the dataset that the header names). Empty when no team is on, so base.yaml's nop exporter stays. JSON is YAML."""
    on = [t for t in doc["teams"] if t["enabled"]]
    if not on:
        return ""
    exporters, plain, metrics = {}, [], []
    for t in on:
        one = {"endpoint": doc["api_url"], "headers": {"x-honeycomb-team": t["ingest_key"]},
               # a team that does not answer: each batch is retried for 5 minutes and then dropped, and the others go on
               "retry_on_failure": {"enabled": True, "max_elapsed_time": "300s"}, "sending_queue": {"queue_size": 200}}
        exporters[f"otlp_http/team-{t['id']}"] = one
        exporters[f"otlp_http/team-{t['id']}-metrics"] = {**one, "headers": {**one["headers"], "x-honeycomb-dataset": METRICS_DATASET}}
        plain.append(f"otlp_http/team-{t['id']}")
        metrics.append(f"otlp_http/team-{t['id']}-metrics")
    return json.dumps({"exporters": exporters, "service": {"pipelines": {"traces": {"exporters": plain}, "logs": {"exporters": plain},
                                                                         "metrics": {"exporters": metrics}}}}, indent=1)


def write_doc(doc):
    """The Secret, then a restart of otel-fanout (it reads FANOUT_CONFIG when it starts)."""
    with tempfile.TemporaryDirectory() as d:
        for name, text in (("teams.json", json.dumps(doc, indent=1)), ("FANOUT_CONFIG", render_config(doc))):
            with open(os.path.join(d, name), "w", opener=lambda p, f: os.open(p, f, 0o600)) as f:
                f.write(text)
        manifest = kubectl("create", "secret", "generic", SECRET, f"--from-file=teams.json={d}/teams.json",
                           f"--from-file=FANOUT_CONFIG={d}/FANOUT_CONFIG", "--dry-run=client", "-o", "yaml").stdout
    kubectl("apply", "-f", "-", stdin=manifest)
    if kubectl("get", "deploy", DEPLOY, check=False).returncode == 0:
        kubectl("rollout", "restart", f"deploy/{DEPLOY}")
        kubectl("rollout", "status", f"deploy/{DEPLOY}", "--timeout=90s")


def auth(api_url, key):
    """The /1/auth answer for a key, or {"error": ...}. The key goes in a header, never in an argument or a log."""
    req = urllib.request.Request(api_url.rstrip("/") + "/1/auth", headers={"X-Honeycomb-Team": key})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        return {"error": f"HTTP {e.code}"}
    except Exception as e:
        return {"error": type(e).__name__}


def check_row(api_url, row):
    """The team of one row with its team and environment slugs, or a list of what is wrong."""
    a, c = auth(api_url, row["ingest_key"]), auth(api_url, row["configuration_key"])
    problems = []
    for what, ans, kind in (("ingest key", a, "ingest"), ("config key", c, "configuration")):
        if "error" in ans:
            problems.append(f"Honeycomb does not accept the {what} ({ans['error']} at {api_url})")
        elif ans.get("type") != kind:
            problems.append(f"the {what} is a {ans.get('type')} key, not {kind}")
    if problems:
        return None, problems
    access = lambda ans: {k for k, v in (ans.get("api_key_access") or {}).items() if v}
    if "createDatasets" not in access(a):
        problems.append("the ingest key may not create datasets")
    missing = [label for perm, label in (("markers", "Manage Markers"), ("createDatasets", "Create Datasets")) if perm not in access(c)]
    if missing:
        problems.append(f"the config key lacks the permission {' and '.join(missing)}")
    slug = lambda ans: (ans["team"]["slug"], ans["environment"]["slug"])
    if slug(a) != slug(c):
        problems.append(f"the two keys belong to different places ({'/'.join(slug(a))} and {'/'.join(slug(c))})")
    if FORBIDDEN in (slug(a)[1].lower(), slug(c)[1].lower()):
        problems.append(f"the keys belong to {FORBIDDEN}, the real application")
    return {**row, "team": slug(a)[0], "environment": slug(a)[1]}, problems


def cmd_keys(args):
    with open(args.file, newline="") as f:
        rows = list(csv.DictReader(f))
    os.remove(args.file)   # like set-honeycomb-keys.sh: the keys do not stay on disk
    cols = (args.id_column, args.name_column, args.ingest_column, args.config_column)
    if rows and any(c not in rows[0] for c in cols):
        sys.exit(f"the CSV needs the columns {', '.join(repr(c) for c in cols)}; it has {', '.join(repr(c) for c in rows[0])}. Nothing was changed.")
    teams, errors = [], []
    for n, r in enumerate(rows, 2):
        tid, name, ingest, config = (r[c].strip() for c in cols)
        if not ingest and not config:
            continue
        if not ID.match(tid):
            errors.append(f"line {n}: the ID {tid!r} must be 1 to 16 letters or digits")
        elif not ingest or not config:
            errors.append(f"line {n} (ID {tid}): it needs both keys")
        else:
            teams.append({"id": tid.lower(), "name": name, "ingest_key": ingest, "configuration_key": config})
    ids = [t["id"] for t in teams]
    errors += [f"the ID {i} is there twice" for i in sorted({i for i in ids if ids.count(i) > 1})]
    if not teams and not errors:
        sys.exit("no rows with keys. Nothing was changed.")
    with concurrent.futures.ThreadPoolExecutor(16) as pool:
        checked = list(pool.map(lambda t: check_row(args.api_url, t), teams))
    for t, (found, problems) in zip(teams, checked):
        errors += [f"ID {t['id']} ({t['name']}): {p}" for p in problems]
        if found and not problems:
            print(f"{t['id']:>4}  {t['name']}: team '{found['team']}', environment '{found['environment']}'")
    slugs = [f["team"] for f, p in checked if f]
    errors += [f"the team {s} is there twice" for s in sorted({s for s in slugs if slugs.count(s) > 1})]
    if errors:
        sys.exit("\n".join(errors) + "\nNothing was changed.")
    doc = read_doc()
    if doc["teams"] and doc["api_url"] != args.api_url:
        sys.exit(f"the stored teams use {doc['api_url']}, not {args.api_url}: run `remove` first. Nothing was changed.")
    old = {t["id"]: t for t in doc["teams"]}
    for found, _ in checked:
        found["enabled"] = old.get(found["id"], {}).get("enabled", False)
        old[found["id"]] = found
    doc = {"api_url": args.api_url, "teams": sorted(old.values(), key=sort_key)}
    write_doc(doc)
    new = [f["id"] for f, _ in checked if not f["enabled"]]
    print(f"stored {len(checked)} teams ({len(doc['teams'])} in all)." + (f" Off until you run: fanout.py on {' '.join(new)}" if new else ""))


def sort_key(t):
    return (not t["id"].isdigit(), int(t["id"]) if t["id"].isdigit() else 0, t["id"])


def cmd_switch(args, on):
    doc = read_doc()
    if not doc["teams"]:
        sys.exit("no teams: run `keys` first.")
    known = {t["id"] for t in doc["teams"]}
    ids = {i.lower() for i in args.ids} or known
    if ids - known:
        sys.exit(f"no team with the ID {', '.join(sorted(ids - known))} (there are {', '.join(t['id'] for t in doc['teams'])}). Nothing was changed.")
    for t in doc["teams"]:
        if t["id"] in ids:
            t["enabled"] = on
    write_doc(doc)
    print_table(doc, None, {})


# the same parsing as services/fakeco/fanout.py (fanout-watch); this script runs on the Box with the standard library only
_COUNTER = re.compile(r'^otelcol_exporter_(sent|send_failed|enqueue_failed)_(?:spans|log_records|metric_points)(?:_total)?\{([^}]*)\}\s+(\S+)', re.M)
_EXPORTER = re.compile(r'exporter="otlp_http/team-([A-Za-z0-9]+?)(?:-metrics)?"')


def parse_counters(text):
    """{team id: {"ok": n, "failed": n}} from otel-fanout's Prometheus metrics, summed over traces, logs and metrics."""
    out = {}
    for kind, labels, value in _COUNTER.findall(text):
        m = _EXPORTER.search(labels)
        if m:
            c = out.setdefault(m.group(1), {"ok": 0.0, "failed": 0.0})
            c["ok" if kind == "sent" else "failed"] += float(value)
    return out


def last_writes(api_url, team, now):
    req = urllib.request.Request(api_url.rstrip("/") + "/1/datasets", headers={"X-Honeycomb-Team": team["configuration_key"]})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            datasets = json.load(r)
    except urllib.error.HTTPError as e:
        return f"HTTP {e.code}", "", ""
    except Exception as e:
        return type(e).__name__, "", ""
    newest = {}
    for d in datasets:
        if d.get("last_written_at"):
            t = datetime.datetime.fromisoformat(d["last_written_at"].replace("Z", "+00:00")).timestamp()
            k = "metrics" if is_metrics(d) else "traces"
            newest[k] = max(newest.get(k, 0), t)
    req = urllib.request.Request(api_url.rstrip("/") + "/1/markers/__all__", headers={"X-Honeycomb-Team": team["configuration_key"]})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            starts = [m.get("start_time") or 0 for m in json.load(r)]
        newest["marker"] = max(starts) if starts else None
    except Exception:
        newest["marker"] = None
    age = lambda k: f"{(now - newest[k]) / 60:.0f}" if newest.get(k) else "never"
    return age("traces"), age("metrics"), age("marker")


def cmd_status(args):
    doc = read_doc()
    if not doc["teams"]:
        print("no teams (the Secret honeycomb-fanout is not there): otel-fanout drops everything.")
        return
    raw = kubectl("get", "--raw", f"/api/v1/namespaces/{NS}/services/http:{DEPLOY}:8888/proxy/metrics", check=False)
    counters = parse_counters(raw.stdout) if raw.returncode == 0 else None
    now = time.time()
    with concurrent.futures.ThreadPoolExecutor(16) as pool:
        ages = dict(zip([t["id"] for t in doc["teams"]], pool.map(lambda t: last_writes(doc["api_url"], t, now) if t["enabled"] else ("", "", ""), doc["teams"])))
    print_table(doc, counters, ages)


def print_table(doc, counters, ages):
    print(f"{'ID':>4}  {'feed':4}  {'traces/logs':>11}  {'metrics':>7}  {'marker':>6}  {'sent ok':>9}  {'failed':>7}  team")
    for t in doc["teams"]:
        c = (counters or {}).get(t["id"], {"ok": 0, "failed": 0})
        tr, me, mk = ages.get(t["id"], ("", "", ""))
        ok, failed = (f"{c['ok']:.0f}", f"{c['failed']:.0f}") if counters is not None else ("", "")
        print(f"{t['id']:>4}  {'on' if t['enabled'] else 'off':4}  {tr:>11}  {me:>7}  {mk:>6}  {ok:>9}  {failed:>7}  {t['team']}")
    if ages:
        print("traces/logs, metrics, marker: minutes since the team's datasets were last written and since its newest marker started;"
              " sent ok and failed: since otel-fanout started"
              + ("" if counters is not None else " (otel-fanout's metrics could not be read)"))
    print(f"{sum(t['enabled'] for t in doc['teams'])} of {len(doc['teams'])} teams on.")


def cmd_remove(args):
    kubectl("delete", "secret", SECRET, "--ignore-not-found")
    if kubectl("get", "deploy", DEPLOY, check=False).returncode == 0:
        kubectl("rollout", "restart", f"deploy/{DEPLOY}")
        kubectl("rollout", "status", f"deploy/{DEPLOY}", "--timeout=90s")
    print(f"Secret {SECRET} deleted: no teams, no keys. otel-fanout drops everything.")


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    k = sub.add_parser("keys")
    k.add_argument("file")
    k.add_argument("--id-column", default="Team #")
    k.add_argument("--name-column", default="team url")
    k.add_argument("--ingest-column", default="ingest key")
    k.add_argument("--config-column", default="config key")
    k.add_argument("--api-url", default=DEFAULT_API)
    for name in ("on", "off"):
        sub.add_parser(name).add_argument("ids", nargs="*")
    sub.add_parser("status")
    sub.add_parser("remove")
    args = p.parse_args(argv)
    if args.cmd == "keys":
        args.api_url = args.api_url.rstrip("/")
        cmd_keys(args)
    elif args.cmd in ("on", "off"):
        cmd_switch(args, args.cmd == "on")
    elif args.cmd == "status":
        cmd_status(args)
    else:
        cmd_remove(args)


if __name__ == "__main__":
    main()
