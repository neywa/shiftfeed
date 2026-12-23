"""The ``articles.notified`` ledger: which articles were already handled by
the notify stage (topic pushes and custom alert rules).

The flags are read once per run and kept in memory. Reads and writes go in
batches, because PostgREST takes the url filter in the request URL.
"""

import time
from collections.abc import Callable, Iterable, Iterator
from urllib.parse import quote

from scraper.supabase_client import SupabaseClient

MAX_BATCH_URLS = 100
# Percent-encoded length of the urls in one request. Proxies commonly refuse
# a request line over 8 KB.
MAX_BATCH_CHARS = 6000
ATTEMPTS = 3


def _quoted(url: str) -> str:
    """``url`` as a quoted PostgREST list item.

    postgrest-py's ``in_()`` adds the quotes but doesn't escape a ``"`` or a
    backslash inside them, so the filter is built here.
    """
    escaped = url.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def _encoded_length(url: str) -> int | None:
    """Length of ``url`` in a request, or None if it can't be sent at all."""
    if "\x00" in url:
        return None  # Postgres refuses it, and the whole batch with it
    try:
        length = len(quote(_quoted(url) + ",", safe=""))
    except UnicodeEncodeError:
        return None
    return length if length <= MAX_BATCH_CHARS else None


def _batches(urls: Iterable[str]) -> Iterator[list[str]]:
    """Distinct ``urls`` in batches within both limits. Unusable ones are
    left out."""
    batch: list[str] = []
    size = 0
    for url in dict.fromkeys(urls):
        length = _encoded_length(url)
        if length is None:
            continue
        if batch and (
            len(batch) == MAX_BATCH_URLS or size + length > MAX_BATCH_CHARS
        ):
            yield batch
            batch, size = [], 0
        batch.append(url)
        size += length
    if batch:
        yield batch


def _in_list(urls: list[str]) -> str:
    return f"({','.join(_quoted(u) for u in urls)})"


def _with_retries(request: Callable):
    """Runs ``request``, up to ``ATTEMPTS`` times. Raises the last error."""
    for attempt in range(1, ATTEMPTS + 1):
        try:
            return request()
        except Exception:
            if attempt == ATTEMPTS:
                raise
            time.sleep(attempt)


class NotifiedCache:
    def __init__(self, supabase_client: SupabaseClient) -> None:
        self.client = supabase_client
        self._new: set[str] = set()

    def load(self, urls: Iterable[str]) -> bool:
        """Reads the flags of ``urls``. Returns False if any read failed; then
        every url counts as notified, so nothing is sent.

        A url without a row is new. A url that can't be looked up (too long
        for a request, or not valid text) counts as notified. It must not
        fail the load, or one bad custom feed entry would stop every push.
        """
        self._new = set()
        urls = set(urls)
        new: set[str] = set()
        looked_up = 0
        try:
            for batch in _batches(sorted(urls)):
                rows = _with_retries(
                    lambda: self.client.client.table("articles")
                    .select("url,notified")
                    .filter("url", "in", _in_list(batch))
                    .execute()
                    .data
                )
                notified = {r["url"] for r in rows or [] if r.get("notified")}
                new.update(u for u in batch if u not in notified)
                looked_up += len(batch)
        except Exception as e:
            # Only the type: the error can quote a url, and the logs are
            # public.
            print(f"Failed to load notified flags: {type(e).__name__}")
            return False
        if looked_up < len(urls):
            print(
                f"Notified flags: {len(urls) - looked_up} url(s) can't be "
                "looked up, so they are not pushed"
            )
        self._new = new
        return True

    def is_notified(self, url: str) -> bool:
        """The flag as loaded, or set since by ``mark_notified``. True for a
        url that wasn't loaded."""
        return url not in self._new

    def mark_notified(self, urls: Iterable[str]) -> None:
        """Marks ``urls``. Never raises: a failed batch is logged, and its
        urls stay new."""
        for batch in _batches(urls):
            try:
                _with_retries(
                    lambda: self.client.client.table("articles")
                    .update({"notified": True}, returning="minimal")
                    .filter("url", "in", _in_list(batch))
                    .execute()
                )
            except Exception as e:
                # Only the type, as in load().
                print(
                    f"Failed to mark {len(batch)} article(s) notified: "
                    f"{type(e).__name__}"
                )
                continue
            self._new.difference_update(batch)
