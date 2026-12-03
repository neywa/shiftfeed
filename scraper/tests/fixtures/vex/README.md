# Red Hat VEX fixtures

Real CSAF VEX files from Red Hat, all downloaded on 2026-12-03. Source URL for
each: `https://security.access.redhat.com/data/csaf/v2/vex/<year>/<file name>`.

No value was edited by hand. Odd entries are kept on purpose, so don't clean
them up.

| File | Source path | Case | Original bytes | Committed bytes | Pruned |
|---|---|---|---|---|---|
| `cve-2026-40467.json` | `2026/cve-2026-40467.json` | (a) partial: OCP 4.22 fixed, 4 and 5 affected | 148,975 | 148,975 | nothing |
| `cve-2026-14456.json` | `2026/cve-2026-14456.json` | (b) two families: ACM 2 affected, OCP 4.22 and 5.0 fixed (5.0 is el9 and el10) | 336,527 | 195,990 | 117 components |
| `cve-2023-27902.json` | `2023/cve-2023-27902.json` | (c) `no_fix_planned` on OCP 3.11 ("Out of support scope") | 17,910 | 17,910 | nothing |
| `cve-2026-91782.json` | `2026/cve-2026-91782.json` | (d) `under_investigation` on OCP 4 and 5 | 85,259 | 85,259 | nothing |
| `cve-2026-139805.json` | `2026/cve-2026-139805.json` | (e) in-scope products only `known_not_affected`, so out of scope; has no `remediations` key | 236,795 | 236,795 | nothing |
| `cve-2023-40188.json` | `2023/cve-2023-40188.json` | (f) RHEL only, so out of scope | 91,267 | 91,267 | nothing |
| `cve-2026-116498.json` | `2026/cve-2026-116498.json` | (g) fully fixed: Service Mesh 3.2, 3.3, 3.4 | 71,003 | 71,003 | nothing |
| `cve-2025-58187.json` | `2025/cve-2025-58187.json` | extra: unversioned CPE `cpe:/a:redhat:multicluster_engine`, many families | 430,295 | 134,772 | 311 components |

## Why case (a) looks like this

In the files sampled on 2026-12-03, no OCP 4.x minor was ever
`known_affected`. Fixes are listed on minor streams, while unfixed OpenShift is
listed on the major-only products. "Partial" therefore means a fixed minor plus
an affected major-only stream.

## How the two large files were pruned

Whole components of out-of-scope products were dropped (their relationships,
then every mention of those ids, then component branches nothing refers to):

- `cve-2026-14456.json`: RPM components of out-of-scope products
- `cve-2025-58187.json`: all components of out-of-scope products

Ids were removed consistently from `relationships`, `product_status`,
`remediations`, `scores`, `threats` and `flags`. Entries left with no ids were
removed. Product entries (the ones with a CPE) were all kept, so some have no
components left. A script checked that the result differs from the original
only by removals and that every remaining id resolves.
