"""In-memory stand-in for the supabase client, enough for the VEX store.

Supports ``table(t).select(cols, count=...).eq().neq().in_().filter()
.is_().gte().like().not_.like().or_().order().limit().range().execute()``, ``upsert(rows,
on_conflict=..., returning=...)``, ``update(values).<filters>`` and ``delete().eq()``, with
the phase9 primary keys and the cve_product_status cascade. No network.
"""

from __future__ import annotations

import copy
from datetime import datetime
from types import SimpleNamespace

from postgrest.utils import sanitize_param

PRIMARY_KEYS = {
    "cve_records": ("cve_id",),
    "cve_product_status": ("cve_id", "family", "product", "stream"),
    "rh_advisories": ("advisory_id",),
    "vex_sync_state": ("id",),
    "vex_sync_failures": ("path",),
    "articles": ("url",),
    "digests": ("digest_date",),
}


class FakeError(Exception):
    pass


def parse_in_list(literal: str) -> list[str]:
    """The values of a PostgREST ``(a,"b")`` list, read the way PostgREST
    does: a backslash inside quotes escapes the next character."""
    assert literal[0] == "(" and literal[-1] == ")", literal
    body, values, i = literal[1:-1], [], 0
    while i < len(body):
        value = ""
        if body[i] == '"':
            i += 1
            while body[i] != '"':
                if body[i] == "\\":
                    i += 1
                value += body[i]
                i += 1
            i += 1
        else:
            while i < len(body) and body[i] != ",":
                value += body[i]
                i += 1
        values.append(value)
        assert i == len(body) or body[i] == ",", f"malformed list: {literal}"
        i += 1
    return values


class _Query:
    def __init__(self, client, table):
        self.client, self.table = client, table
        self.op = None
        self.columns = None
        self.rows = None
        self.on_conflict = None
        self.filters = []
        self.window = None
        self.count = None
        self.ordering = []
        self.max_rows = None
        self.values = None

    # builders
    def select(self, columns, count=None):
        self.op, self.columns, self.count = "select", columns, count
        return self

    def update(self, values, **_):
        self.op, self.values = "update", values
        return self

    def upsert(self, rows, on_conflict="", returning=None, **_):
        rows = [rows] if isinstance(rows, dict) else rows
        self.op, self.rows, self.on_conflict = "upsert", rows, on_conflict
        return self

    def delete(self, returning=None, **_):
        self.op = "delete"
        return self

    def eq(self, column, value):
        self.filters.append(lambda r: r.get(column) == value)
        return self

    def neq(self, column, value):
        # PostgREST's array literal "{}" means an empty array
        if value == "{}":
            self.filters.append(lambda r: bool(r.get(column)))
        else:
            self.filters.append(lambda r: r.get(column) != value)
        return self

    def in_(self, column, values):
        # Through postgrest-py's own quoting, which escapes nothing: a quote
        # or a backslash in a value breaks the filter here as it does live.
        return self.filter(
            column, "in", f"({','.join(map(sanitize_param, values))})"
        )

    def _in(self, column, values):
        values = set(values)
        self.filters.append(lambda r: r.get(column) in values)
        return self

    def filter(self, column, operator, criteria):
        assert operator == "in", "only the in operator is supported"
        return self._in(column, parse_in_list(criteria))

    def is_(self, column, value):
        assert value == "null", "only is_(col, 'null') is supported"
        self.filters.append(lambda r: r.get(column) is None)
        return self

    def gte(self, column, value):
        # Timestamps compare as instants, like Postgres, not as strings.
        bound = _ts(value)
        self.filters.append(
            lambda r: r.get(column) is not None and _ts(r[column]) >= bound
        )
        return self

    def like(self, column, pattern):
        assert pattern.endswith("%"), "only prefix patterns are supported"
        prefix = pattern[:-1]
        assert not set(prefix) & set("%_*\\"), pattern
        self.filters.append(lambda r: r[column].startswith(prefix))
        return self

    @property
    def not_(self):
        return _Not(self)

    def or_(self, filters):
        """``column.is.null`` and ``column.eq.value`` terms only."""
        tests = []
        for term in filters.split(","):
            column, operator, value = term.split(".", 2)
            assert (operator, value) == ("is", "null") or operator == "eq", term
            tests.append((column, None if operator == "is" else value))
        self.filters.append(lambda r: any(r.get(c) == v for c, v in tests))
        return self

    def order(self, column, desc=False, **_):
        self.ordering.append((column, desc))
        return self

    def limit(self, n):
        self.max_rows = n
        return self

    def range(self, start, end):
        self.window = (start, end)
        return self

    def _match(self, row):
        return all(f(row) for f in self.filters)

    def execute(self):
        client, store = self.client, self.client.tables.setdefault(self.table, {})
        client.calls.append((self.op, self.table,
                             len(self.rows) if self.rows is not None else None))
        if client.fail is not None and client.fail(self):
            raise FakeError(f"injected failure on {self.op} {self.table}")
        if self.op == "select":
            cols = [c.strip() for c in self.columns.split(",")]
            matched = [r for _, r in sorted(store.items()) if self._match(r)]
            # last key first: each sort is stable, so the first key wins
            for column, desc in reversed(self.ordering):
                # nulls last ascending, like Postgres
                matched.sort(
                    key=lambda r: (r.get(column) is None,
                                   _ts(r.get(column))),
                    reverse=desc,
                )
            total = len(matched)
            rows = [{c: copy.deepcopy(r.get(c)) for c in cols} for r in matched]
            if self.window:
                rows = rows[self.window[0]:self.window[1] + 1]
            if self.max_rows is not None:
                rows = rows[:self.max_rows]
            return SimpleNamespace(
                data=rows, count=total if self.count else None
            )
        if self.op == "update":
            for row in store.values():
                if self._match(row):
                    row.update(copy.deepcopy(self.values))
            return SimpleNamespace(data=[])
        if self.op == "upsert":
            pk = PRIMARY_KEYS[self.table]
            assert self.on_conflict == ",".join(pk), self.on_conflict
            for row in self.rows:
                if self.table == "cve_product_status":
                    assert (row["cve_id"],) in client.tables.get(
                        "cve_records", {}
                    ), "foreign key"
                key = tuple(row[k] for k in pk)
                merged = dict(store.get(key, {}))
                merged.update(copy.deepcopy(row))
                store[key] = merged
            return SimpleNamespace(data=[])
        if self.op == "delete":
            gone = [k for k, r in store.items() if self._match(r)]
            for key in gone:
                del store[key]
            if self.table == "cve_records":
                ids = {k[0] for k in gone}
                streams = client.tables.setdefault("cve_product_status", {})
                for key in [k for k in streams if k[0] in ids]:
                    del streams[key]
            return SimpleNamespace(data=[])
        raise AssertionError(f"no op on {self.table}")


class _Not:
    def __init__(self, query):
        self.query = query

    def like(self, column, pattern):
        self.query.like(column, pattern)
        test = self.query.filters.pop()
        self.query.filters.append(lambda r: not test(r))
        return self.query


class FakeClient:
    def __init__(self):
        self.tables: dict[str, dict[tuple, dict]] = {}
        self.calls: list[tuple] = []
        # fail(query) -> bool; True raises FakeError for that request
        self.fail = None

    def table(self, name):
        return _Query(self, name)

    def rows(self, table):
        return [r for _, r in sorted(self.tables.get(table, {}).items())]

    def writes(self):
        return [c for c in self.calls if c[0] in ("upsert", "delete", "update")]


def _ts(value):
    """ISO strings as aware datetimes, so ordering/gte match Postgres."""
    if isinstance(value, str):
        try:
            return datetime.fromisoformat(value.replace("Z", "+00:00"))
        except ValueError:
            return value
    return value
