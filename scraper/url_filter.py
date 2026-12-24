"""Safe ``url in (...)`` filters for the ``articles`` table.

PostgREST takes the filter in the request URL, so the urls go in batches of
limited encoded length. Use both together::

    for batch in batches(urls):
        query.filter("url", "in", in_list(batch))
"""

from collections.abc import Iterable, Iterator
from urllib.parse import quote

MAX_BATCH_URLS = 100
# Percent-encoded length of the urls in one request. Proxies commonly refuse
# a request line over 8 KB.
MAX_BATCH_CHARS = 6000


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


def batches(urls: Iterable[str]) -> Iterator[list[str]]:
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


def in_list(urls: list[str]) -> str:
    return f"({','.join(_quoted(u) for u in urls)})"
