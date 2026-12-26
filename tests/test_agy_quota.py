"""Tests for the agy-quota reader and the numbers it hands the widget.

Run with: python3 -m pytest tests
"""

import contextlib
import datetime
import io
import importlib.machinery
import importlib.util
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / "bin" / "agy-quota"
HOUR = 3_600_000


@pytest.fixture()
def quota(tmp_path, monkeypatch):
  """The reader imported as a module, writing into a throwaway cache."""
  monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path / "cache"))
  loader = importlib.machinery.SourceFileLoader("agy_quota_under_test", str(HELPER))
  spec = importlib.util.spec_from_loader(loader.name, loader)
  module = importlib.util.module_from_spec(spec)
  loader.exec_module(module)
  return module


def payload(weekly=0.5, five=0.3, reset="2026-01-02T00:00:00Z"):
  return {"command": {"data": {"groups": [
    {"name": "Gemini", "buckets": [
      {"id": "gemini-weekly", "name": "Weekly", "remaining_fraction": weekly, "reset_time": reset},
      {"id": "gemini-5h", "name": "5-hour", "remaining_fraction": five, "reset_time": reset},
    ]},
  ]}}}


def rec_at(quota, when, weekly=0.5, five=0.3, reset="2026-01-02T00:00:00Z"):
  return quota.record(True, quota.normalize(payload(weekly, five, reset)), when)


def sample(when, weekly, five=0.3, reset="2026-01-02T00:00:00Z"):
  return {"t": when, "b": {"gemini-weekly": weekly, "gemini-5h": five},
          "r": {"gemini-weekly": reset, "gemini-5h": reset}}


def test_fraction_only_trusts_real_fractions(quota):
  assert quota.fraction(0.7442) == 0.7442
  assert quota.fraction(0) == 0
  assert quota.fraction(1) == 1
  for junk in (True, False, None, "0.5", 1.5, -0.1, float("nan"), float("inf")):
    assert quota.fraction(junk) is None, junk


def test_normalize_reads_every_group_and_bucket(quota):
  groups = quota.normalize(payload(0.74, 0.01))
  assert [group["name"] for group in groups] == ["Gemini"]
  buckets = groups[0]["buckets"]
  assert [bucket["id"] for bucket in buckets] == ["gemini-weekly", "gemini-5h"]
  assert buckets[0]["remaining"] == 0.74
  assert buckets[0]["resetsAt"] == "2026-01-02T00:00:00Z"


def test_normalize_keeps_unknown_names_and_survives_junk(quota):
  groups = quota.normalize({"command": {"data": {"groups": [
    {"name": "Mystery", "buckets": [
      {"id": "odd-one", "name": "Something new", "remaining_fraction": None},
      "not a bucket",
    ]},
    "not a group",
  ]}}})
  assert len(groups) == 1
  bucket = groups[0]["buckets"][0]
  assert bucket["label"] == "Something new"
  assert bucket["remaining"] is None


def test_normalize_of_an_empty_answer_is_empty(quota):
  assert quota.normalize({}) == []
  assert quota.normalize({"command": {"data": {}}}) == []


def test_classify_names_the_failure(quota):
  cases = [
    (quota.ShapeError("nope"), "shape"),
    (subprocess.TimeoutExpired(["agy"], 45), "timeout"),
    (RuntimeError("agy: not logged in"), "signed-out"),
    (RuntimeError("certificate verify failed"), "tls"),
    (RuntimeError("Name resolution failure"), "offline"),
    (RuntimeError("something else entirely"), "other"),
  ]
  for error, expected in cases:
    reason, hint = quota.classify(error)
    assert reason == expected, error
    if expected != "other":
      assert hint, expected


def test_fresh_reading_is_reused_without_a_second_probe(quota, monkeypatch):
  calls = []

  def fake_fetch():
    calls.append(1)
    return payload()

  monkeypatch.setattr(quota, "fetch", fake_fetch)
  first = quota.current()
  assert first["ok"] is True and len(calls) == 1
  # A second caller inside the freshness window shares the first answer.
  assert quota.current() == first
  assert len(calls) == 1
  assert quota.current(force=True)["ok"] is True
  assert len(calls) == 2


def test_a_failed_read_keeps_the_last_numbers(quota, monkeypatch):
  monkeypatch.setattr(quota, "fetch", lambda: payload())
  quota.current()

  def offline():
    raise RuntimeError("Name resolution failure")

  monkeypatch.setattr(quota, "fetch", offline)
  rec = quota.current(force=True)
  assert rec["ok"] is False
  assert rec["reason"] == "offline"
  assert rec["groups"], "the last known numbers stay on the bar"
  assert rec["hint"]


def test_a_queued_read_is_not_a_failure(quota, monkeypatch):
  monkeypatch.setattr(quota, "fetch", lambda: payload())
  good = quota.current()

  @contextlib.contextmanager
  def contended(wait_seconds=0):
    yield False

  monkeypatch.setattr(quota, "fetch_lock", contended)
  queued = quota.current(force=True)
  # Another reader is mid-fetch: the numbers stay valid, they just are not new.
  assert queued["ok"] is True
  assert queued["reason"] == "busy"
  assert queued["groups"] == good["groups"]


def test_a_first_read_that_fails_says_so(quota, monkeypatch):
  monkeypatch.setattr(quota, "fetch", lambda: (_ for _ in ()).throw(RuntimeError("nope")))
  rec = quota.current()
  assert rec["ok"] is False and rec["groups"] == [] and rec["error"]


def test_history_throttles_repeats_but_never_a_refill(quota):
  history = {"samples": [], "refill": None}
  quota.append_sample(history, rec_at(quota, 1_000_000, weekly=0.5))
  assert len(history["samples"]) == 1
  # Ten seconds later, same numbers: not worth a sample.
  quota.append_sample(history, rec_at(quota, 1_010_000, weekly=0.5))
  assert len(history["samples"]) == 1
  # A meter moving up is always worth keeping, even inside the gap.
  quota.append_sample(history, rec_at(quota, 1_020_000, weekly=0.9))
  assert len(history["samples"]) == 2
  # An ordinary drop after the gap is kept too.
  quota.append_sample(history, rec_at(quota, 1_090_000, weekly=0.85))
  assert len(history["samples"]) == 3


def test_history_keeps_its_window_and_cap(quota):
  history = {"samples": [sample(0, 0.5)] * 5, "refill": None}
  quota.append_sample(history, rec_at(quota, 1000))
  # Everything older than the keep window falls off.
  assert all(entry["t"] >= 1000 - quota.HISTORY_KEEP_MS for entry in history["samples"])
  assert len(history["samples"]) <= quota.HISTORY_MAX


def test_read_history_survives_a_broken_file(quota):
  quota.cache_dir()
  quota.history_path().write_text("{not json", encoding="utf-8")
  assert quota.read_history() == {"samples": [], "refill": None}
  quota.history_path().write_text('["not", "an", "object"]', encoding="utf-8")
  assert quota.read_history()["samples"] == []


def test_pace_measures_the_drain_and_the_runway(quota):
  # 90% -> 50% across eight hours is five points an hour, so the fifty points
  # left at the end last ten more.
  samples = [sample(i * HOUR, 0.9 - 0.05 * i) for i in range(9)]
  pace = quota.pace_for(samples, "gemini-weekly")
  assert pace is not None
  assert pace["perHour"] == pytest.approx(-0.05, abs=0.002)
  assert pace["emptyInMs"] == pytest.approx(10 * HOUR, rel=0.05)
  assert pace["samples"] == 9


def test_pace_is_silent_until_it_has_enough_to_say(quota):
  assert quota.pace_for([], "gemini-weekly") is None
  assert quota.pace_for([sample(0, 0.5), sample(HOUR, 0.4)], "gemini-weekly") is None
  # Three samples, but inside a few minutes: too short a span to trust.
  close = [sample(i * 60_000, 0.5 - 0.01 * i) for i in range(3)]
  assert quota.pace_for(close, "gemini-weekly") is None


def test_pace_restarts_the_fit_after_a_refill(quota):
  drained = [sample(i * HOUR, 0.9 - 0.1 * i) for i in range(6)]
  refilled = [sample(6 * HOUR, 0.95), sample(7 * HOUR, 0.93), sample(8 * HOUR, 0.91)]
  pace = quota.pace_for(drained + refilled, "gemini-weekly")
  assert pace is not None
  # Only the window after the refill counts, so the rate is 2 points an hour.
  assert pace["perHour"] == pytest.approx(-0.02, abs=0.002)
  assert pace["sinceMs"] == 6 * HOUR


def test_pace_of_a_flat_meter_has_no_runway(quota):
  flat = [sample(i * HOUR, 0.5) for i in range(5)]
  pace = quota.pace_for(flat, "gemini-weekly")
  assert pace["emptyInMs"] is None
  assert pace["perHour"] == 0


def bucket(remaining=0.5, reset_in_hours=3.0):
  when = datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(hours=reset_in_hours)
  return {"id": "gemini-weekly", "remaining": remaining, "resetsAt": when.strftime("%Y-%m-%dT%H:%M:%SZ")}


def test_low_watermark_comes_from_the_setting_then_the_environment(quota, monkeypatch):
  monkeypatch.delenv("AGY_QUOTA_LOW", raising=False)
  monkeypatch.setattr(quota, "bar_setting", lambda name, fallback=None: 35 if name == "lowWatermark" else fallback)
  assert quota.low_watermark() == pytest.approx(0.35)
  # The environment wins, for a one-off run.
  monkeypatch.setenv("AGY_QUOTA_LOW", "50")
  assert quota.low_watermark() == pytest.approx(0.50)
  # A fraction is accepted as well as a percent.
  monkeypatch.setenv("AGY_QUOTA_LOW", "0.4")
  assert quota.low_watermark() == pytest.approx(0.40)
  # Junk falls back to the stock 20%, and the ends stay sane.
  monkeypatch.setenv("AGY_QUOTA_LOW", "nonsense")
  assert quota.low_watermark() == pytest.approx(quota.LOW_WATERMARK)
  monkeypatch.setenv("AGY_QUOTA_LOW", "150")
  assert quota.low_watermark() == pytest.approx(0.99)


def test_watch_pings_at_the_configured_watermark(quota, monkeypatch):
  spoken = []
  monkeypatch.setattr(quota, "send", lambda head, body, urgency="normal": spoken.append(head))
  monkeypatch.setattr(quota, "low_watermark", lambda: 0.5)
  readings = [rec_at(quota, 1, weekly=0.6), rec_at(quota, 2, weekly=0.4)]
  monkeypatch.setattr(quota, "current", lambda force=False: readings.pop(0))
  assert quota.watch() == 0 and spoken == []
  assert quota.watch() == 0 and len(spoken) == 1
  assert "under 50%" in spoken[0], "the ping names the configured line"


def test_compact_is_one_short_line(quota, monkeypatch):
  monkeypatch.setattr(quota, "bar_setting", lambda name, fallback=None: "Gemini" if name == "provider" else fallback)
  rec = rec_at(quota, 1, weekly=0.57, five=0.34)
  rec["groups"][0]["buckets"][0]["verdict"] = {"kind": "short", "marginMs": HOUR}
  assert quota.compact(rec) == "57%w 34%5h!"
  rec["groups"][0]["buckets"][0]["verdict"] = {"kind": "lasts", "marginMs": HOUR}
  assert quota.compact(rec) == "57%w 34%5h"
  assert quota.compact({"groups": []}) == "no quota"


def test_provider_prefix_follows_the_setting(quota, monkeypatch):
  monkeypatch.setattr(quota, "bar_setting", lambda name, fallback=None: "Claude/GPT" if name == "provider" else fallback)
  assert quota.provider_prefix() == "3p-"
  monkeypatch.setattr(quota, "bar_setting", lambda name, fallback=None: fallback)
  assert quota.provider_prefix() == "gemini-"


def test_verdict_says_whether_it_lasts_until_the_reset(quota):
  # Three hours of window, five hours of quota: it lasts, with time spare.
  safe = quota.verdict_for(bucket(0.5, 3), {"perHour": -0.1, "emptyInMs": 5 * HOUR})
  assert safe["kind"] == "lasts"
  assert safe["marginMs"] == pytest.approx(2 * HOUR, rel=0.02)
  # Three hours of window, one hour of quota: it runs dry with two hours to go.
  short = quota.verdict_for(bucket(0.5, 3), {"perHour": -0.5, "emptyInMs": HOUR})
  assert short["kind"] == "short"
  assert short["marginMs"] == pytest.approx(2 * HOUR, rel=0.02)


def test_verdict_of_an_empty_or_unmeasured_meter(quota):
  assert quota.verdict_for(bucket(0.0, 3), {"perHour": -0.1, "emptyInMs": HOUR})["kind"] == "empty"
  assert quota.verdict_for(bucket(0.5, 3), None) is None
  # A flat series: nothing is draining, so it lasts and quotes no margin.
  flat = quota.verdict_for(bucket(0.5, 3), {"perHour": 0.0, "emptyInMs": None})
  assert flat == {"kind": "lasts", "marginMs": None}
  # A window that already reset cannot be projected.
  assert quota.verdict_for(bucket(0.5, -1), {"perHour": -0.1, "emptyInMs": HOUR}) is None


def test_verdict_note_words(quota):
  assert quota.verdict_note({"kind": "short", "marginMs": 4 * HOUR}) == "runs out 4h 0m before the reset"
  assert quota.verdict_note({"kind": "lasts", "marginMs": 2 * HOUR + 1800_000}) == "lasts until reset, 2h 30m spare"
  assert quota.verdict_note({"kind": "lasts", "marginMs": None}) == ""
  assert quota.verdict_note(None) == ""


def test_pace_needs_the_bucket_to_be_there(quota):
  assert quota.pace_for([{"t": 0, "b": {}}, {"t": HOUR, "b": {}}, {"t": 2 * HOUR, "b": {}}], "gemini-weekly") is None


def test_series_keeps_two_days_and_caps_the_points(quota):
  now = 100 * HOUR
  samples = [sample(now - i * HOUR, 0.5) for i in range(60)]
  series = quota.series_for(samples, "gemini-weekly", now)
  assert len(series) <= quota.SERIES_MAX_POINTS
  assert min(point[0] for point in series) >= now - quota.SERIES_WINDOW_MS
  assert all(len(point) == 2 for point in series)


def test_refill_without_moving_the_deadline(quota):
  history = {"samples": [sample(0, 0.1)], "refill": None}
  rec = rec_at(quota, HOUR, weekly=0.9, reset="2026-01-02T00:00:00Z")
  found = quota.detect_refill(history, rec)
  assert found["at"] == HOUR
  assert found["buckets"][0]["id"] == "gemini-weekly"
  assert found["buckets"][0]["movedDeadline"] is False
  assert found["buckets"][0]["label"] == "Gemini Weekly"


def test_refill_that_opens_a_new_window(quota):
  history = {"samples": [sample(0, 0.1, reset="2026-01-02T00:00:00Z")], "refill": None}
  rec = rec_at(quota, HOUR, weekly=0.9, reset="2026-01-09T00:00:00Z")
  found = quota.detect_refill(history, rec)
  assert found["buckets"][0]["movedDeadline"] is True


def test_no_jump_means_no_refill(quota):
  history = {"samples": [sample(0, 0.5)], "refill": None}
  assert quota.detect_refill(history, rec_at(quota, HOUR, weekly=0.4)) is None


def test_pace_note_words(quota):
  assert quota.pace_note({"perHour": -0.05, "latest": 0.4, "emptyInMs": 8 * HOUR}) == "5.0%/h, empty in 8h 0m"
  assert quota.pace_note({"perHour": -0.12, "latest": 0.5, "emptyInMs": HOUR}) == "12%/h, empty in 1h 0m"
  assert quota.pace_note({"perHour": 0.0, "latest": 0.5}) == "holding"
  assert quota.pace_note({"perHour": 0.0, "latest": 0}) == "empty"
  assert quota.pace_note(None) == ""


def test_text_reports_pace_and_refill_provenance(quota):
  rec = rec_at(quota, quota.now_ms(), weekly=0.5)
  bucket = rec["groups"][0]["buckets"][0]
  bucket["pace"] = {"perHour": -0.05, "latest": 0.5, "emptyInMs": 10 * HOUR}
  rec["refill"] = {"at": quota.now_ms() - HOUR, "buckets": [
    {"id": "gemini-weekly", "label": "Gemini Weekly", "movedDeadline": False}]}
  printed = quota.text(rec)
  assert "50% left" in printed
  assert "5.0%/h, empty in 10h 0m" in printed
  assert "deadline unchanged" in printed


def test_watch_is_quiet_until_something_happens(quota, monkeypatch):
  spoken = []
  monkeypatch.setattr(quota, "send", lambda head, body, urgency="normal": spoken.append((head, body)))
  readings = [
    rec_at(quota, 1, weekly=0.5),
    rec_at(quota, 2, weekly=0.15),
    rec_at(quota, 3, weekly=0.12),
    rec_at(quota, 4, weekly=0.9),
  ]
  monkeypatch.setattr(quota, "current", lambda force=False: readings.pop(0))

  assert quota.watch() == 0 and spoken == [], "the first run only learns the numbers"
  assert quota.watch() == 0 and len(spoken) == 1, "crossing under 20% speaks once"
  assert "under 20%" in spoken[0][0]
  assert quota.watch() == 0 and len(spoken) == 1, "staying low does not repeat"
  assert quota.watch() == 0 and len(spoken) == 2
  assert "refilled" in spoken[1][0]


def test_watch_warns_once_when_the_week_will_not_last(quota, monkeypatch):
  spoken = []
  monkeypatch.setattr(quota, "send", lambda head, body, urgency="normal": spoken.append((head, body)))

  def reading(margin):
    rec = rec_at(quota, 1, weekly=0.5)
    rec["groups"][0]["buckets"][0]["verdict"] = (
      {"kind": "short", "marginMs": margin} if margin else {"kind": "lasts", "marginMs": 6 * HOUR})
    return rec

  readings = [reading(4 * HOUR), reading(4 * HOUR), reading(None), reading(4 * HOUR), reading(4 * HOUR)]
  monkeypatch.setattr(quota, "current", lambda force=False: readings.pop(0))

  assert quota.watch() == 0 and spoken == [], "the first run only learns"
  assert quota.watch() == 0 and len(spoken) == 1
  assert "will not last" in spoken[0][0]
  assert "4h" in spoken[0][1]
  assert quota.watch() == 0 and len(spoken) == 1, "a healthy pace clears the flag quietly"
  assert quota.watch() == 0 and len(spoken) == 1, "still short: no repeat inside the same window"


def test_watch_says_nothing_when_the_read_failed(quota, monkeypatch):
  spoken = []
  monkeypatch.setattr(quota, "send", lambda head, body, urgency="normal": spoken.append(head))
  monkeypatch.setattr(quota, "current", lambda force=False: quota.record(False, [], 0, "nope", "offline"))
  assert quota.watch() == 1
  assert spoken == []


def test_cli_prints_json_even_when_agy_fails(tmp_path):
  env = {**os.environ, "XDG_CACHE_HOME": str(tmp_path / "cache"), "AGY_QUOTA_BIN": "/bin/false"}
  result = subprocess.run([sys.executable, str(HELPER), "--json", "--force"],
                          capture_output=True, text=True, env=env, timeout=120)
  rec = json.loads(result.stdout)
  assert rec["ok"] is False
  assert rec["groups"] == []
  assert rec["error"]
  assert result.returncode == 1


def test_cli_text_mode_still_explains_itself(tmp_path):
  env = {**os.environ, "XDG_CACHE_HOME": str(tmp_path / "cache"), "AGY_QUOTA_BIN": "/bin/false"}
  result = subprocess.run([sys.executable, str(HELPER), "--text", "--force"],
                          capture_output=True, text=True, env=env, timeout=120)
  assert "quota unavailable" in result.stdout


def test_every_string_the_widget_asks_for_exists():
  qml = (ROOT / "BarWidget.qml").read_text(encoding="utf-8")
  keys = set(re.findall(r'strings\.t\("([^"]+)"\)', qml))
  table = json.loads((ROOT / "i18n" / "en.json").read_text(encoding="utf-8"))
  missing = sorted(key for key in keys if key not in table)
  assert not missing, missing


def test_the_ids_the_widget_builds_are_the_ids_agy_sends(quota):
  # The bar picks a meter as provider prefix + window, so those two strings have
  # to keep matching what the CLI reports for each group.
  groups = quota.normalize({"command": {"data": {"groups": [
    {"name": "Gemini", "buckets": [{"id": "gemini-weekly"}, {"id": "gemini-5h"}]},
    {"name": "Claude/GPT", "buckets": [{"id": "3p-weekly"}, {"id": "3p-5h"}]},
  ]}}})
  ids = {bucket["id"] for group in groups for bucket in group["buckets"]}
  assert {"gemini-weekly", "gemini-5h", "3p-weekly", "3p-5h"} == ids
  assert [group["name"] for group in groups] == ["Gemini", "Claude/GPT"]
  for prefix in ("gemini-", "3p-"):
    for window in ("weekly", "5h"):
      assert prefix + window in ids


def test_window_helper_toggles_and_carries_its_seed(tmp_path):
  env = {**os.environ, "XDG_STATE_HOME": str(tmp_path / "state"), "XDG_CACHE_HOME": str(tmp_path / "cache")}
  helper = ROOT / "bin" / "agy-quota-widget"

  def run(*args):
    return subprocess.run([str(helper), *args], capture_output=True, text=True, env=env, timeout=60)

  assert run("window", "fivehour", "Weekly").stdout.strip() == "fivehour"
  stored = json.loads((tmp_path / "state" / "agy-quota" / "window.json").read_text())
  assert stored == {"metric": "fivehour", "seed": "Weekly"}
  # Toggling reads the stored window, not the setting.
  assert run("window", "toggle", "Weekly").stdout.strip() == "weekly"
  assert run("window", "toggle", "Weekly").stdout.strip() == "fivehour"
  assert run("window", "nonsense").returncode == 2


def test_doctor_reports_even_when_agy_is_broken(tmp_path):
  env = {**os.environ, "XDG_CACHE_HOME": str(tmp_path / "cache"),
         "XDG_STATE_HOME": str(tmp_path / "state"), "AGY_QUOTA_BIN": "/bin/false"}
  result = subprocess.run([sys.executable, str(HELPER), "--doctor"],
                          capture_output=True, text=True, env=env, timeout=120)
  assert "agy-quota" in result.stdout
  assert "quota read" in result.stdout
  assert "failed" in result.stdout
  assert "history" in result.stdout
  assert "bar" in result.stdout
  assert result.returncode == 1, "a doctor that found a broken meter says so in its exit code"


def test_version_comes_from_the_manifest(tmp_path):
  env = {**os.environ, "XDG_CACHE_HOME": str(tmp_path / "cache"), "AGY_QUOTA_BIN": "/bin/false"}
  result = subprocess.run([sys.executable, str(HELPER), "--version"],
                          capture_output=True, text=True, env=env, timeout=60)
  manifest = json.loads((ROOT / "manifest.json").read_text())
  assert result.stdout.strip() == manifest["version"]


def test_manifest_agrees_with_the_files_beside_it():
  manifest = json.loads((ROOT / "manifest.json").read_text(encoding="utf-8"))
  assert re.fullmatch(r"\d+\.\d+\.\d+", manifest["version"])
  assert (ROOT / manifest["entryPoints"]["barWidget"]).exists()
  assert (ROOT / "i18n" / "en.json").exists()
  schema = manifest["barWidget"]["schema"]
  keys = {item["key"] for item in schema}
  assert set(manifest["barWidget"]["defaults"]) == keys
  for item in schema:
    if item["type"] == "enum":
      assert item["defaultValue"] in item["options"], item["key"]


def test_read_capped_stops_at_the_ceiling(quota):
  assert quota.read_capped(io.BytesIO(b"small"), 10) == b"small"
  with pytest.raises(RuntimeError):
    quota.read_capped(io.BytesIO(b"x" * 11), 10)


def test_a_flooding_cli_is_cut_off_instead_of_buffered(quota, monkeypatch, tmp_path):
  script = tmp_path / "flood"
  script.write_text("#!/usr/bin/env bash\nhead -c 20000000 /dev/zero | tr '\\0' 'x'\n")
  script.chmod(0o755)
  monkeypatch.setattr(quota, "AGY", str(script))
  with pytest.raises(RuntimeError, match="far more than a quota summary"):
    quota.fetch()


def test_state_files_are_replaced_not_followed(quota, tmp_path):
  """A symlink planted at a state path is replaced, not written through: the
  temporary is exclusive and the rename does not follow the link."""
  cache = tmp_path / "cache" / "agy-quota"
  cache.mkdir(parents=True)
  outside = tmp_path / "outside.txt"
  outside.write_text("keep")
  os.symlink(outside, cache / "last.json")
  quota.write_last({"ok": True, "groups": []})
  assert outside.read_text() == "keep"
  assert not (cache / "last.json").is_symlink()
  assert json.loads((cache / "last.json").read_text())["ok"] is True


def test_a_state_file_past_the_ceiling_reads_as_absent(quota, tmp_path):
  small = tmp_path / "small.json"
  small.write_text('{"ok": 1}')
  assert quota.read_json(small, None) == {"ok": 1}
  huge = tmp_path / "huge.json"
  huge.write_text('{"pad": "' + "x" * quota.MAX_STATE_BYTES + '"}')
  assert quota.read_json(huge, "fallback") == "fallback"


def test_normalize_keeps_four_meters_and_clips_them(quota):
  groups = [{"name": "g" * 500, "buckets": [
      {"id": "i" * 500, "name": "n" * 500, "remaining_fraction": 0.5,
       "reset_time": "r" * 500, "description": "d" * 5000} for _ in range(40)]}
    for _ in range(20)]
  kept = quota.normalize({"command": {"data": {"groups": groups}}})
  assert len(kept) == quota.MAX_GROUPS
  assert all(len(group["buckets"]) <= quota.MAX_BUCKETS for group in kept)
  bucket = kept[0]["buckets"][0]
  assert len(kept[0]["name"]) == 64
  assert len(bucket["id"]) == 64 and len(bucket["resetsAt"]) == 64
  assert len(bucket["detail"]) == quota.MAX_FIELD


def test_the_widget_helper_replaces_its_state_file(tmp_path):
  """Same guarantee in bash: the helper's mktemp temporary is exclusive, so a
  symlink at window.json is replaced rather than written through."""
  state = tmp_path / "state" / "agy-quota"
  state.mkdir(parents=True)
  outside = tmp_path / "outside.txt"
  outside.write_text("keep")
  os.symlink(outside, state / "window.json")
  env = {**os.environ, "XDG_STATE_HOME": str(tmp_path / "state")}
  done = subprocess.run([str(ROOT / "bin" / "agy-quota-widget"), "window", "weekly"],
                        capture_output=True, text=True, env=env, timeout=60)
  assert done.returncode == 0, done.stderr
  assert outside.read_text() == "keep"
  assert not (state / "window.json").is_symlink()
  assert json.loads((state / "window.json").read_text())["metric"] == "weekly"
