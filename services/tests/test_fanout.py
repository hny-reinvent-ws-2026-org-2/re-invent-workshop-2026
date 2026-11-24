"""The class fan-out: markers reach the teams that are on and no others, otel-fanout gets exporters only for them, and fanout-watch turns a team
that gets no data into numbers that grow. No cluster, no network."""
import asyncio, datetime, importlib.util, json, pathlib, time

import httpx

from fakeco import fanout, honeycomb

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "scripts" / "fanout.py"
spec = importlib.util.spec_from_file_location("fanout_script", SCRIPT)
script = importlib.util.module_from_spec(spec)
spec.loader.exec_module(script)


def teams_file(tmp_path, monkeypatch, enabled):
    doc = {"api_url": "https://api.honeycomb.io", "teams": [
        {"id": tid, "name": f"n{tid}", "team": f"team-{tid}", "environment": "e", "ingest_key": f"ingest-{tid}", "configuration_key": f"config-{tid}",
         "enabled": tid in enabled} for tid in ("1", "2", "i1")]}
    (tmp_path / "teams.json").write_text(json.dumps(doc))
    monkeypatch.setenv("FAKECO_FANOUT_FILE", str(tmp_path / "teams.json"))
    return doc


def test_markers_go_to_main_and_the_teams_that_are_on(tmp_path, monkeypatch):
    teams_file(tmp_path, monkeypatch, enabled={"2", "i1"})
    monkeypatch.setenv("HONEYCOMB_CONFIGURATION_KEY", "config-main")
    monkeypatch.delenv("HONEYCOMB_DOGFOOD_CONFIGURATION_KEY", raising=False)
    monkeypatch.setattr(honeycomb, "_info", {})
    monkeypatch.setattr(honeycomb, "_tried_at", {})
    posted = []

    async def request(target, method, path, json=None):
        if path == "/1/auth":
            if target[2] == "config-i1":
                raise httpx.ConnectError("down")   # one team that does not answer: the others still get the marker
            return {"team": {"slug": "t"}, "environment": {"slug": "e"}}
        posted.append(target[2])
    monkeypatch.setattr(honeycomb, "_request", request)
    took = asyncio.run(honeycomb.marker("deploy abc", "deploy", time.time()))
    assert sorted(posted) == ["config-2", "config-main"]
    assert took is False   # not every destination took it


def test_otel_fanout_gets_exporters_only_for_the_teams_that_are_on(tmp_path, monkeypatch):
    doc = teams_file(tmp_path, monkeypatch, enabled={"2"})
    cfg = json.loads(script.render_config(doc))
    assert sorted(cfg["exporters"]) == ["otlp_http/team-2", "otlp_http/team-2-metrics"]
    assert cfg["exporters"]["otlp_http/team-2"]["headers"] == {"x-honeycomb-team": "ingest-2"}
    assert cfg["exporters"]["otlp_http/team-2-metrics"]["headers"] == {"x-honeycomb-team": "ingest-2", "x-honeycomb-dataset": "fakeco-metrics"}
    pipes = cfg["service"]["pipelines"]
    assert pipes["traces"]["exporters"] == pipes["logs"]["exporters"] == ["otlp_http/team-2"]
    assert pipes["metrics"]["exporters"] == ["otlp_http/team-2-metrics"]
    for t in doc["teams"]:
        t["enabled"] = False
    assert script.render_config(doc) == ""   # base.yaml's nop exporter stays


def test_watch_reports_missing_data_and_failed_sends_as_numbers(tmp_path, monkeypatch):
    teams_file(tmp_path, monkeypatch, enabled={"1", "2"})
    iso = lambda minutes_ago: datetime.datetime.fromtimestamp(time.time() - minutes_ago * 60, datetime.timezone.utc).isoformat()
    sent = {"1": 100, "2": 0}

    def answer(req):
        if req.url.path == "/metrics":
            return httpx.Response(200, text="".join(
                f'otelcol_exporter_sent_spans_total{{exporter="otlp_http/team-{t}",service_name="otelcol-k8s"}} {n}\n'
                f'otelcol_exporter_send_failed_metric_points_total{{exporter="otlp_http/team-{t}-metrics"}} {50 if t == "2" else 0}\n' for t, n in sent.items()))
        if req.headers["X-Honeycomb-Team"] == "config-1":   # traces 3 minutes ago, metrics 12 minutes ago (a newer team: its own metrics dataset)
            return httpx.Response(200, json=[{"slug": "concierge-api", "last_written_at": iso(30)}, {"slug": "loadgen", "last_written_at": iso(3)},
                                             {"slug": "metrics", "dataset_type": "metrics", "last_written_at": iso(12)}])
        return httpx.Response(200, json=[])   # team 2 never got anything

    async def run():
        prev = {"started": time.time() - 15 * 60}   # fanout-watch has been running for 15 minutes
        async with httpx.AsyncClient(transport=httpx.MockTransport(answer), base_url="http://x") as c:
            first = {e["team_id"]: e for e in await fanout.check(prev, "http://x/metrics", c)}
            sent["1"] = 130
            second = {e["team_id"]: e for e in await fanout.check(prev, "http://x/metrics", c)}
            sent["1"] = 5   # otel-fanout restarted: its counters start again
            third = {e["team_id"]: e for e in await fanout.check(prev, "http://x/metrics", c)}
        return first, second, third

    first, second, third = asyncio.run(run())
    assert 2.9 <= first["1"]["minutes_since_last_trace_write"] <= 3.1 and 11.9 <= first["1"]["minutes_since_last_metrics_write"] <= 12.1
    assert first["1"]["minutes_since_last_write"] == first["1"]["minutes_since_last_metrics_write"]   # the worse of the two
    assert first["2"]["minutes_since_last_write"] == fanout.NEVER and first["2"]["sends_failed"] == 50
    assert first["1"]["minutes_since_last_ok_send"] == 0 and 14.9 <= first["2"]["minutes_since_last_ok_send"] <= 15.1   # team 2 never sent
    assert first["i1"]["enabled"] is False and "minutes_since_last_write" not in first["i1"]
    assert (second["1"]["sends_ok"], second["2"]["sends_failed"]) == (30, 0)   # since the last check
    assert third["1"]["sends_ok"] == 5


def test_a_check_becomes_one_gauge_point_per_team_and_nothing_is_repeated():
    from opentelemetry.sdk.metrics import _Gauge
    from opentelemetry.sdk.metrics.export import AggregationTemporality, InMemoryMetricReader
    reader = InMemoryMetricReader(preferred_temporality={_Gauge: AggregationTemporality.DELTA})   # as exporter() asks
    instruments = fanout.gauges(fanout.meter_provider(reader))
    fanout.record(instruments, [
        {"team_id": "1", "name": "n1", "team": "team-1", "enabled": True, "sends_ok": 30.0, "sends_failed": 0.0, "minutes_since_last_ok_send": 0,
         "minutes_since_last_trace_write": 3.0, "minutes_since_last_metrics_write": 12.0, "minutes_since_last_write": 12.0},
        {"team_id": "i1", "name": "ni1", "team": "team-i1", "enabled": False, "sends_ok": 0.0, "sends_failed": 0.0}])

    def points():
        data = reader.get_metrics_data()
        return {(m.name, p.attributes["team.id"]): (p.value, dict(p.attributes))
                for rm in (data.resource_metrics if data else []) for sm in rm.scope_metrics for m in sm.metrics for p in m.data.data_points}

    got = points()
    assert got[("fanout.team.minutes_since_last_write", "1")][0] == 12.0 and got[("fanout.team.sends_ok", "1")][0] == 30.0
    assert got[("fanout.team.sends_ok", "1")][1] == {"team.id": "1", "team.name": "n1", "team.slug": "team-1", "fanout.enabled": True}
    assert ("fanout.team.minutes_since_last_ok_send", "i1") not in got and got[("fanout.team.sends_ok", "i1")][1]["fanout.enabled"] is False
    assert points() == {}   # no check since: a stopped or stuck watcher sends no old values
