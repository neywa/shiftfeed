"""The notified ledger: batching, url escaping and failure behaviour.

No network. The fake client parses the ``in`` list the way PostgREST does,
and the request size is measured on real, unsent postgrest requests.
"""

from types import SimpleNamespace

import httpx
import pytest
from postgrest import SyncPostgrestClient

from scraper import notified_cache as nc
from scraper import url_filter
from scraper.notified_cache import NotifiedCache
from scraper.tests.fake_supabase import FakeClient

AWKWARD = [
    "https://a.example/x,y?z=1,2",
    'https://a.example/say"hi"',
    'https://a.example/x","https://a.example/other',
    "https://a.example/back\\slash",
    'https://a.example/end\\"',
    "https://a.example/file.yaml#4.20.47",
    "https://a.example/p%20q?a=b&c=d+e",
    "https://a.example/(paren)",
    "https://a.example/žluťoučký/日本",
    "plain",
]


@pytest.fixture(autouse=True)
def no_sleep(monkeypatch):
    monkeypatch.setattr(nc.time, "sleep", lambda _s: None)


def _cache(rows: dict[str, bool]) -> tuple[NotifiedCache, FakeClient]:
    client = FakeClient()
    client.tables["articles"] = {
        (u,): {"url": u, "notified": flag} for u, flag in rows.items()
    }
    return NotifiedCache(SimpleNamespace(client=client)), client


def _flags(client: FakeClient) -> dict[str, bool]:
    return {r["url"]: r["notified"] for r in client.rows("articles")}


def test_flags_and_missing_rows():
    cache, _ = _cache({"done": True, "waiting": False})
    assert cache.load(["done", "waiting", "no-row"])
    assert cache.is_notified("done")
    assert not cache.is_notified("waiting")
    assert not cache.is_notified("no-row"), "a url without a row is new"
    assert cache.is_notified("never-loaded"), "unknown must not be pushed"


@pytest.mark.parametrize("url", AWKWARD)
def test_awkward_urls_match_exactly(url):
    others = {u: False for u in AWKWARD if u != url}
    others["https://a.example/other"] = False
    cache, client = _cache({url: True, **others})
    assert cache.load([url, *others])
    assert [u for u in [url, *others] if cache.is_notified(u)] == [url]

    cache, client = _cache({url: False, **others})
    cache.load([url])
    cache.mark_notified([url])
    assert cache.is_notified(url)
    assert _flags(client) == {url: True, **others}


def test_requests_stay_within_the_size_limits():
    urls = [f"{u}/{i}/{'é,' * (i % 90)}" for i in range(60) for u in AWKWARD]
    urls += [f"https://a.example/{i}" for i in range(250)]
    batches = list(url_filter.batches(urls + urls))
    assert [u for b in batches for u in b] == urls, "each url once, in order"
    assert max(len(b) for b in batches) == url_filter.MAX_BATCH_URLS
    rest = SyncPostgrestClient("https://db.example/rest/v1")
    for batch in batches:
        query = (
            rest.from_("articles")
            .select("url,notified")
            .filter("url", "in", url_filter.in_list(batch))
        )
        sent = httpx.URL(
            "https://db.example/rest/v1/articles", params=query.request.params
        )
        assert len(str(sent)) < url_filter.MAX_BATCH_CHARS + 200
        # The filter survives the encoding, "#" and "&" included.
        assert sent.params["url"] == f"in.{url_filter.in_list(batch)}"


@pytest.mark.parametrize(
    "bad", ["https://a.example/" + "x" * 7000, "a\x00b", "a\ud800b"]
)
def test_an_unusable_url_does_not_block_the_others(bad, capsys):
    cache, client = _cache({"ok": False})
    assert cache.load(["ok", bad])
    assert not cache.is_notified("ok")
    assert cache.is_notified(bad), "never pushed"
    cache.mark_notified(["ok", bad])
    assert _flags(client) == {"ok": True}
    out = capsys.readouterr().out
    assert "1 url(s) can't be looked up" in out
    assert "a.example" not in out


def test_a_short_problem_is_retried():
    cache, client = _cache({"done": True, "waiting": False})
    failures = iter([True, True, False])
    client.fail = lambda _q: next(failures)
    assert cache.load(["done", "waiting"])
    assert cache.is_notified("done") and not cache.is_notified("waiting")


def test_a_failed_load_makes_nothing_new(monkeypatch):
    monkeypatch.setattr(url_filter, "MAX_BATCH_URLS", 1)
    cache, client = _cache({})
    # The first batch loads, the second never does.
    client.fail = lambda _q: len(client.calls) > 1
    assert cache.load(["a", "b"]) is False
    assert len(client.calls) == 1 + nc.ATTEMPTS
    assert cache.is_notified("a") and cache.is_notified("b")


def test_a_failed_write_keeps_the_others(monkeypatch, capsys):
    monkeypatch.setattr(url_filter, "MAX_BATCH_URLS", 1)
    cache, client = _cache({"a": False, "b": False, "c": False})
    cache.load(["a", "b", "c"])
    client.fail = lambda q: q._match({"url": "b"})
    cache.mark_notified(["a", "b", "c"])
    assert _flags(client) == {"a": True, "b": False, "c": True}
    assert not cache.is_notified("b")
    assert "Failed to mark 1 article(s) notified: FakeError" in (
        capsys.readouterr().out
    )


def test_nothing_to_do_makes_no_request():
    cache, client = _cache({})
    assert cache.load([])
    cache.mark_notified([])
    assert client.calls == []
