# Red Hat CSAF advisory fixtures

Real CSAF advisory files from Red Hat, all downloaded on 2026-12-03. Source URL
for each: `https://security.access.redhat.com/data/csaf/v2/advisories/<year>/<file name>`.

No value was edited by hand. Titles below are copied verbatim from
`document.title`.

| File | Case | Title | Original bytes | Committed bytes | Pruned |
|---|---|---|---|---|---|
| `rhsa-2026_89197.json` | OCP z-stream; the fix named by VEX fixture `cve-2026-40467` | Red Hat Security Advisory: OpenShift Container Platform 4.22.20 bug fix and security update | 472,273 | 44,419 | 1 of 4 components, 55 of 58 vulnerabilities |
| `rhsa-2025_0048.json` | OpenShift Virtualization | Red Hat Security Advisory: OpenShift Virtualization 4.17.3 Images | 235,185 | 16,199 | 101 of 104 components |
| `rhsa-2025_9294.json` | OpenShift Pipelines | Red Hat Security Advisory: Red Hat OpenShift Pipelines Release 1.17.2 | 469,729 | 31,178 | 105 of 108 components |
| `rhsa-2025_19375.json` | Advanced Cluster Security | Red Hat Security Advisory: RHACS 4.8.5 security and bug fix update | 124,078 | 17,452 | 42 of 45 components |
| `rhsa-2026_107028.json` | No version: Service Mesh 3.x names only the Kiali version; the fix named by VEX fixture `cve-2026-116498` | Red Hat Security Advisory: Kiali 2.17.17 for Red Hat OpenShift Service Mesh 3.2 | 67,705 | 67,705 | nothing |
| `rhsa-2026_73165.json` | No version: 2026 OpenShift Virtualization advisories have no z-version and timestamp tags | Red Hat Security Advisory: OpenShift Virtualization v4.22 Images | 18,856 | 18,856 | nothing |
| `rhsa-2023_7342.json` | OCP with misleading tags: `v4.11.8-N` is the extras operator's version, not OCP 4.11.8 | Red Hat Security Advisory: OpenShift Container Platform 4.11 low-latency extras update | 25,187 | 25,187 | nothing |

## File names

`RHSA-2025:0048` is `2025/rhsa-2025_0048.json`: lowercased, `:` becomes `_`,
and the number is zero-padded to at least 4 digits. Longer numbers are used
as they are (`rhsa-2026_107028.json`). The unpadded `rhsa-2025_48.json` is a
404.

## How the large files were pruned

Per product, the first 3 components were kept (ones whose purl carries a
`tag=` first). The rest were dropped: their relationships, their component
branches, and every mention of their ids in `product_status`, `remediations`,
`scores`, `threats` and `flags`. Entries left with no ids were removed.
`rhsa-2026_89197.json` also lost all but 3 vulnerabilities (kept:
CVE-2025-35973, CVE-2026-0799, CVE-2026-40467). The parser never reads
vulnerabilities.

Every product entry with a CPE and the whole `document` section were kept.
A script checked that each result differs from the original only by removals
and that every remaining id resolves.
