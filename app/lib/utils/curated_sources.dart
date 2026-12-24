/// A source the scraper collects for everyone.
class CuratedSource {
  /// Exactly the name on the articles (`articles.source`).
  final String name;

  /// What it brings, only where the name doesn't say enough.
  final String? subtitle;

  const CuratedSource(this.name, [this.subtitle]);
}

/// Every curated source, in display order: the phone's Settings screen lists
/// them in its Sources card. On desktop the left panel lists the sources.
///
/// scraper/tests/test_source_list.py parses this list and fails unless its
/// names are exactly the ones the scraper emits. Keep one entry per line,
/// with the name in single quotes; the formatter would split the long ones.
// dart format off
const kCuratedSources = <CuratedSource>[
  CuratedSource('Red Hat Blog'),
  CuratedSource('Red Hat Developer'),
  CuratedSource('Red Hat Security', "CVEs from Red Hat's VEX files"),
  CuratedSource('Red Hat Operator Life Cycles', 'New operator versions'),
  CuratedSource('Azure Red Hat OpenShift'),
  CuratedSource('OCP Versions', 'OpenShift stable channels'),
  CuratedSource('GitHub Releases', 'operator-sdk, ROSA, Argo CD, Tekton, Istio, Quay'),
  CuratedSource('Kubernetes Blog'),
  CuratedSource('Last Week in Kubernetes Development'),
  CuratedSource('CNCF Blog'),
  CuratedSource('Istio Blog'),
  CuratedSource('Sysdig'),
  CuratedSource('Aqua Security'),
  CuratedSource('Hacker News', 'Posts about OpenShift'),
  CuratedSource('HackerNoon', 'Kubernetes and DevOps posts'),
];
// dart format on
