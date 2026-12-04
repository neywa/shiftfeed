"""In-memory stand-in for the supabase client, enough for the VEX store.

Supports ``table(t).select(cols).eq().neq().in_().range().execute()``,
``upsert(rows, on_conflict=..., returning=...)`` and ``delete().eq()``, with
the phase9 primary keys and the cve_product_status cascade. No network.
"""

from __future__ import annotations

import copy
from types import SimpleNamespace

PRIMARY_KEYS = {
    "cve_records": ("cve_id",),
    "cve_product_status": ("cve_id", "family", "product", "stream"),
    "rh_advisories": ("advisory_id",),
    "vex_sync_state": ("id",),
    "vex_sync_failures": ("path",),
}


class FakeError(Exception):
    pass


class _Query:
    def __init__(self, client, table):
        self.client, self.table = client, table
        self.op = None
        self.columns = None
        self.rows = None
        self.on_conflict = None
        self.filters = []
        self.window = None

    # builders
    def select(self, columns):
        self.op, self.columns = "select", columns
        return self

    def upsert(self, rows, on_conflict="", returning=None, **_):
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
        values = set(values)
        self.filters.append(lambda r: r.get(column) in values)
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
            cols = self.columns.split(",")
            rows = [
                {c: copy.deepcopy(r.get(c)) for c in cols}
                for _, r in sorted(store.items()) if self._match(r)
            ]
            if self.window:
                rows = rows[self.window[0]:self.window[1] + 1]
            return SimpleNamespace(data=rows)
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
        return [c for c in self.calls if c[0] in ("upsert", "delete")]
