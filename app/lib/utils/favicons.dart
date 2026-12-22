/// Source name → its icon file in assets/favicons/.
///
/// A source with no entry has no icon of its own: [faviconAsset] returns
/// null and `SourceIcon` (widgets/source_icon.dart) draws a neutral RSS
/// icon. There is deliberately no default file: a default of one company's
/// logo put the Red Hat hat on Aqua Security and on every Pro user's custom
/// feed.
///
/// Every curated source the scraper emits needs an entry here.
/// scraper/tests/test_source_icons.py parses this map and fails if one is
/// missing.
const _faviconMap = {
  'Red Hat Blog': 'assets/favicons/redhat.png',
  'Red Hat Developer': 'assets/favicons/developers-redhat.png',
  'Red Hat Security': 'assets/favicons/redhat.png',
  'OCP Versions': 'assets/favicons/redhat.png',
  'Red Hat Operator Life Cycles': 'assets/favicons/redhat.png',
  'Kubernetes Blog': 'assets/favicons/kubernetes.png',
  'CNCF Blog': 'assets/favicons/cncf.png',
  'Hacker News': 'assets/favicons/hackernews.png',
  'Reddit r/openshift': 'assets/favicons/reddit.png',
  'GitHub Releases': 'assets/favicons/github.png',
  'HackerNoon': 'assets/favicons/hackernoon.png',
  'Istio Blog': 'assets/favicons/istio.png',
  'Sysdig': 'assets/favicons/sysdig.png',
  'Aqua Security': 'assets/favicons/aquasec.png',
  'Last Week in Kubernetes Development': 'assets/favicons/lwkd.png',
  'Azure Red Hat OpenShift': 'assets/favicons/azure.png',
};

/// The icon file for [source], or null when it has none.
String? faviconAsset(String source) => _faviconMap[source];

/// Every mapped file, for the test that checks they exist on disk.
Iterable<String> get faviconAssets => _faviconMap.values;
