# Release History

| Version   | # | Letter | Codename        |
|-----------|---|--------|-----------------|
| 1.2.4     | 9 | A      | Alpine Atlas    |
| 1.2.4     | 9 | H      | Helm Harbor     |
| 1.2.5     | 10 | I      | Ingress Insight |
| 1.2.6     | 11 | J      | Jetstream Junction |
| 1.2.7     | 12 | K      | Kubelet Keystone |
| 1.2.8     | 13 | L      | Lattice Launchpad |
| 1.2.9     | 14 | M      | Manifest Momentum |
| 1.2.10    | 15 | N      | Nimbus Nexus |
| 1.3.0     | 16 | O      | Orbit Overlay |
| 1.3.1     | 17 | P      | Pod Pipeline |
| 1.3.2     | 18 | Q      | Quorum Quickstart |
| 1.3.3     | 19 | R      | Rolling Restart |
| 1.3.4     | 20 | S      | Sidecar Sync |
| 1.3.5     | 21 | T      | Taint Toleration |
| 1.3.6     | 22 | U      | Uncordon Upgrade |
| 1.3.7     | 23 | V      | Volume Vault |

## 1.3.7 — Volume Vault

- CVE list: simpler rows, and all sort and filter options in one FILTERS sheet.
- CVE detail: a clearer layout that shows each component as Fixed or Not fixed.
- OpenShift Versions: compact rows with phase, EUS and support end dates.
- The main feed no longer repeats Red Hat CVE pages; they live on the CVEs tab.
- Headers line up across tabs, so nothing jumps when you switch; contact email on About.

## 1.3.6 — Uncordon Upgrade

- New CVE catalogue built from Red Hat's VEX data: every CVE affecting OpenShift and its operators, with fix status per product stream and linked advisories.
- Filter CVEs by severity, fix status, product family and component, and sort by published date, fix date or CVE ID.
- Side-by-side list and detail view on wide screens; the desktop sidebar's Latest CVEs now open straight into that detail.

## 1.3.5 — Taint Toleration

- OpenShift 5.x support: 5.0 now appears on the Versions screen.
- Support phases (Full support / Maintenance / EUS) now come live from Red Hat's lifecycle data, including EUS Term 2/3, so 4.14 and 4.16 show as EUS.
- Release notifications fire again for every OpenShift stable update.
