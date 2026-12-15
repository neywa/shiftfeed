"""Tests for scraper.backfill_ocp_releases (no git, no network)."""

from __future__ import annotations

import os
import shutil
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace

import pytest

from scraper import backfill_ocp_releases as bf
from scraper.sources.ocp_versions import _channel_file_url, _promotion_article

UTC = timezone.utc

# Oldest first, as `git log --first-parent --diff-merges=first-parent
# --reverse -p --format=@@COMMIT@@ %H %cI`.
LOG = """\
@@COMMIT@@ aaa111 2025-10-21T13:18:56+02:00

diff --git a/channels/stable-4.20.yaml b/channels/stable-4.20.yaml
index 1..2 100644
--- a/channels/stable-4.20.yaml
+++ b/channels/stable-4.20.yaml
@@ -10,2 +10,4 @@ versions:
 - 4.19.17
+- 4.19.18
+- 4.20.0
@@COMMIT@@ bbb222 2025-11-06T06:56:47Z

diff --git a/channels/stable-4.19.yaml b/channels/stable-4.19.yaml
--- a/channels/stable-4.19.yaml
+++ b/channels/stable-4.19.yaml
@@ -1,1 +1,2 @@
+- 4.20.9
diff --git a/channels/stable-4.20.yaml b/channels/stable-4.20.yaml
--- a/channels/stable-4.20.yaml
+++ b/channels/stable-4.20.yaml
@@ -12,1 +12,2 @@
 - 4.20.0
+- 4.20.1
+- 4.19.58
@@COMMIT@@ ccc333 2025-11-20T10:00:00Z

diff --git a/channels/stable-4.20.yaml b/channels/stable-4.20.yaml
--- a/channels/stable-4.20.yaml
+++ b/channels/stable-4.20.yaml
@@ -12,2 +12,1 @@
-- 4.20.1
-- 4.20.2
@@COMMIT@@ ddd444 2025-12-01T09:00:00Z

diff --git a/channels/stable-4.20.yaml b/channels/stable-4.20.yaml
--- a/channels/stable-4.20.yaml
+++ b/channels/stable-4.20.yaml
@@ -12,1 +12,2 @@
+- 4.20.1
+- 4.20.4
+- 4.20.49
"""


def _parse():
    return bf.parse_promotions(LOG, "stable-4.20.yaml", 4, 20)


# --- parser ---------------------------------------------------------------


def test_parser_first_add_wins_and_is_utc():
    got = _parse()
    assert got["4.20.0"] == datetime(2025, 10, 21, 11, 18, 56, tzinfo=UTC)
    # Re-added on 2025-12-01 after a removal: the first add still wins.
    assert got["4.20.1"] == datetime(2025, 11, 6, 6, 56, 47, tzinfo=UTC)


def test_parser_ignores_other_minor_lines():
    got = _parse()
    assert "4.19.18" not in got and "4.19.58" not in got


def test_parser_ignores_removals_and_headers():
    # 4.20.2 only ever appears on a removal line.
    assert "4.20.2" not in _parse()


def test_parser_multi_channel_commit_counts_only_target_file():
    # bbb222 also adds "- 4.20.9" to stable-4.19.yaml: not ours.
    got = _parse()
    assert "4.20.9" not in got
    assert set(got) == {"4.20.0", "4.20.1", "4.20.4", "4.20.49"}


def test_channel_versions_at_head_own_minor_only():
    text = "name: stable-4.20\nversions:\n- 4.19.58\n- 4.20.0\n- 4.20.10\n"
    assert bf.channel_versions_at_head(text, 4, 20) == {"4.20.0", "4.20.10"}


# --- skip rules -----------------------------------------------------------


@pytest.mark.parametrize(
    "version,titles,expected",
    [
        ("4.20.4", ["OpenShift 4.20.49 is now stable"], False),
        ("4.20.4", ["OpenShift 4.20.4 is now stable"], True),
        (
            "4.20.4",
            ["OpenShift 4.20 stable channel now available — latest: 4.20.4"],
            True,
        ),
        ("4.20.4", ["OpenShift 14.20.4 is now stable"], False),
        ("4.20.49", ["OpenShift 4.20.4 is now stable"], False),
        ("4.20.4", [], False),
    ],
)
def test_title_matches_word_boundary(version, titles, expected):
    assert bf.title_matches(version, titles) is expected


def _channel(at_head=None):
    promotions = _parse()
    return bf.Channel(
        filename="stable-4.20.yaml",
        major=4,
        minor=20,
        promotions=promotions,
        at_head=set(promotions) if at_head is None else at_head,
    )


SINCE_ALL = datetime(2025, 1, 1, tzinfo=UTC)


def test_plan_skips_existing_url():
    url = bf.build_row(_channel(), "4.20.4", SINCE_ALL)["url"]
    assert url.endswith("stable-4.20.yaml#4.20.4")
    plan = bf.plan_rows([_channel()], SINCE_ALL, {url}, [])
    assert plan.per_channel["4.20"].skipped_existing == 1
    assert url not in {r["url"] for r in plan.rows}


def test_plan_title_match_does_not_swallow_longer_version():
    titles = ["OpenShift 4.20 stable channel now available — latest: 4.20.49"]
    plan = bf.plan_rows([_channel()], SINCE_ALL, set(), titles)
    written = {r["url"].rsplit("#", 1)[1] for r in plan.rows}
    assert "4.20.49" not in written
    assert "4.20.4" in written
    assert plan.per_channel["4.20"].skipped_title == 1


def test_plan_skips_pulled_versions():
    ch = _channel(at_head={"4.20.0", "4.20.1", "4.20.49"})
    plan = bf.plan_rows([ch], SINCE_ALL, set(), [])
    assert plan.per_channel["4.20"].skipped_pulled == 1  # 4.20.4
    assert len(plan.rows) == 3


def test_plan_since_cutoff():
    since = datetime(2025, 11, 1, tzinfo=UTC)
    plan = bf.plan_rows([_channel()], since, set(), [])
    stats = plan.per_channel["4.20"]
    assert stats.promoted == 3  # 4.20.0 (Oct 21) is before the cutoff
    assert "4.20.0" not in {r["url"].rsplit("#", 1)[1] for r in plan.rows}


def test_plan_same_commit_versions_newer_sorts_first():
    plan = bf.plan_rows([_channel()], SINCE_ALL, set(), [])
    by_v = {r["url"].rsplit("#", 1)[1]: r["published_at"] for r in plan.rows}
    # 4.20.4 and 4.20.49 share commit ddd444.
    assert by_v["4.20.49"] > by_v["4.20.4"]


# --- row shape ------------------------------------------------------------


def test_rows_match_live_builder_plus_backfill_columns():
    plan = bf.plan_rows([_channel()], SINCE_ALL, set(), [])
    row = next(r for r in plan.rows if r["url"].endswith("#4.20.0"))
    assert row["created_at"] == row["published_at"]
    assert row["notified"] is True
    ts = datetime(2025, 10, 21, 11, 18, 56, tzinfo=UTC)
    live = _promotion_article("stable-4.20.yaml", "4.20", "4.20.0", None, ts)
    expected = live.to_dict()
    assert {k: row[k] for k in expected} == expected
    assert "update" in row["tags"] and "from" not in row["summary"]


# --- main(): dry run and --commit -----------------------------------------


class _Q:
    def __init__(self, client):
        self.client = client
        self.filters = []

    def select(self, cols):
        self.op, self.cols = "select", cols
        return self

    def like(self, col, pattern):
        prefix = pattern.rstrip("%")
        self.filters.append(lambda r: r[col].startswith(prefix))
        return self

    def eq(self, col, value):
        self.filters.append(lambda r: r[col] == value)
        return self

    def range(self, start, end):
        self.window = (start, end)
        return self

    def upsert(self, rows, on_conflict="", ignore_duplicates=False):
        self.op = "upsert"
        self.rows, self.on_conflict = rows, on_conflict
        self.ignore_duplicates = ignore_duplicates
        return self

    def execute(self):
        if self.op == "select":
            rows = [
                {self.cols: r[self.cols]}
                for r in self.client.rows
                if all(f(r) for f in self.filters)
            ]
            return SimpleNamespace(data=rows[self.window[0] : self.window[1] + 1])
        self.client.upserts.append(self)
        if self.client.fail_upsert:
            raise RuntimeError("boom")
        return SimpleNamespace(data=[])


class FakeClient:
    def __init__(self, rows=(), fail_upsert=False):
        self.rows = list(rows)
        self.upserts: list[_Q] = []
        self.fail_upsert = fail_upsert
        self.client = self

    def table(self, name):
        assert name == "articles"
        return _Q(self)


@pytest.fixture
def fake_repo(monkeypatch):
    monkeypatch.setattr(bf, "ensure_repo", lambda d: None)
    monkeypatch.setattr(bf, "load_channels", lambda d: [_channel()])


EXISTING = {
    "url": _channel_file_url("stable-4.20.yaml", "4.20.1"),
    "title": "OpenShift 4.20.1 is now stable",
    "source": "OCP Versions",
}


def test_dry_run_makes_zero_writes(fake_repo, capsys):
    client = FakeClient([EXISTING])
    rc = bf.main(["--since", "2025-01-01"], client=client)
    assert rc == 0
    assert client.upserts == []
    out = capsys.readouterr().out
    assert "DRY RUN" in out
    assert "TOTAL to write=3 skipped(existing)=1" in out


def test_commit_writes_insert_only(fake_repo):
    client = FakeClient()
    rc = bf.main(["--commit", "--since", "2025-01-01"], client=client)
    assert rc == 0
    assert [len(q.rows) for q in client.upserts] == [4]
    for q in client.upserts:
        assert q.on_conflict == "url"
        assert q.ignore_duplicates is True
        assert all(r["notified"] is True for r in q.rows)


def test_default_batch_is_100():
    client = FakeClient()
    rows = [{"url": f"u{i}"} for i in range(250)]
    sent, errors = bf.write_rows(client, rows)
    assert (sent, errors) == (250, [])
    assert [len(q.rows) for q in client.upserts] == [100, 100, 50]


def test_commit_write_error_exits_nonzero(fake_repo, capsys):
    client = FakeClient(fail_upsert=True)
    rc = bf.main(["--commit", "--since", "2025-01-01"], client=client)
    assert rc == 1
    assert "ERROR batch 1" in capsys.readouterr().out


def test_default_repo_dir_is_cache():
    assert bf.DEFAULT_REPO_DIR == Path.home() / ".cache/shiftfeed/cincinnati-graph-data"


# --- real git: a promotion is dated by its landing on master --------------


def _git_at(repo: Path, when: str, *args: str) -> None:
    env = {
        **os.environ,
        "GIT_AUTHOR_DATE": when,
        "GIT_COMMITTER_DATE": when,
        "GIT_AUTHOR_NAME": "t",
        "GIT_AUTHOR_EMAIL": "t@example.com",
        "GIT_COMMITTER_NAME": "t",
        "GIT_COMMITTER_EMAIL": "t@example.com",
        "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_CONFIG_NOSYSTEM": "1",
    }
    subprocess.run(
        ["git", "-C", str(repo), *args], check=True, capture_output=True, env=env
    )


@pytest.mark.skipif(shutil.which("git") is None, reason="git not installed")
def test_load_channels_dates_by_merge_onto_master(tmp_path):
    repo = tmp_path / "repo"
    (repo / "channels").mkdir(parents=True)
    channel = repo / "channels" / "stable-4.20.yaml"
    t0, t1, t2, t3, t4 = (
        f"2026-01-0{d}T10:00:00+00:00" for d in range(1, 6)
    )
    _git_at(repo, t0, "init", "-q", "-b", "master")
    channel.write_text("versions:\n- 4.19.1\n- 4.20.0\n")
    _git_at(repo, t0, "add", ".")
    _git_at(repo, t0, "commit", "-qm", "direct: 4.20.0")

    # PR branch commit at T1 adds 4.20.1 ...
    _git_at(repo, t1, "checkout", "-qb", "promote")
    channel.write_text("versions:\n- 4.19.1\n- 4.20.0\n- 4.20.1\n")
    _git_at(repo, t1, "commit", "-qam", "promote 4.20.1")

    # ... master moves on at T2 (so the merge can't fast-forward) ...
    _git_at(repo, t2, "checkout", "-q", "master")
    (repo / "other.txt").write_text("x\n")
    _git_at(repo, t2, "add", ".")
    _git_at(repo, t2, "commit", "-qm", "unrelated")

    # ... and the PR merges at T3: that is the promotion time.
    _git_at(repo, t3, "merge", "-q", "--no-ff", "-m", "Merge promote", "promote")

    # A direct commit to master at T4 still works.
    channel.write_text(
        "versions:\n- 4.19.1\n- 4.20.0\n- 4.20.1\n- 4.20.2\n"
    )
    _git_at(repo, t4, "commit", "-qam", "direct: 4.20.2")

    (ch,) = bf.load_channels(repo)
    ts = lambda s: datetime.fromisoformat(s)  # noqa: E731
    assert ch.promotions == {
        "4.20.0": ts(t0),
        "4.20.1": ts(t3),
        "4.20.2": ts(t4),
    }
    assert ch.at_head == {"4.20.0", "4.20.1", "4.20.2"}
