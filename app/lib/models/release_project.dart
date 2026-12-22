import 'package:flutter/material.dart';

import 'article.dart';

/// One project on the releases screen: a PROJECT pill and a row label.
///
/// [tag] is the `articles.tags` value that marks the project. Null only for
/// ALL, which filters nothing.
class ReleaseProject {
  final String label;
  final String? tag;

  const ReleaseProject(this.label, this.tag);

  @override
  String toString() => 'ReleaseProject($label, $tag)';
}

/// The single source for the releases screen's PROJECT pills (in this
/// order) and its row labels ([releaseProjectOf]).
///
/// OPENSHIFT is `stable-channel`, which only scraper/sources/ocp_versions.py
/// sets (on stable promotions and new stable channels); `openshift` is not
/// unique enough, since other sources use it too. It sits right after ALL.
/// The GitHub tags come from `GITHUB_REPOS` in
/// scraper/sources/github_releases.py (`sdk` is operator-sdk). OPERATORS is
/// `layered-release`, the push-silent tag operator_lifecycles.py puts on
/// layered-product GAs; listing them here is display only.
const List<ReleaseProject> kReleaseProjects = [
  ReleaseProject('ALL', null),
  ReleaseProject('OPENSHIFT', 'stable-channel'),
  ReleaseProject('ARGO CD', 'argocd'),
  ReleaseProject('TEKTON', 'tekton'),
  ReleaseProject('ISTIO', 'istio'),
  ReleaseProject('QUAY', 'quay'),
  ReleaseProject('OPERATOR SDK', 'sdk'),
  ReleaseProject('ROSA', 'rosa'),
  ReleaseProject('OPERATORS', 'layered-release'),
];

/// The first [kReleaseProjects] entry whose tag [article] carries, or null
/// when it carries none (the row then shows `article.source`). Never a
/// guess.
ReleaseProject? releaseProjectOf(Article article) {
  for (final p in kReleaseProjects) {
    final tag = p.tag;
    if (tag != null && article.tags.contains(tag)) return p;
  }
  return null;
}

/// The icon for an OpenShift release: a stable promotion or a new stable
/// channel. Shared by the releases screen's project cell and the desktop
/// sidebar's LATEST OCP RELEASES rows, so the two can't drift.
const IconData kOcpReleaseIcon = Icons.layers;

/// The icon for every other release (GitHub releases, operator GAs, a row
/// with no project). Shared by the releases screen's project cell and the
/// desktop sidebar's LATEST RELEASES rows.
const IconData kReleaseIcon = Icons.rocket_launch;

/// [kOcpReleaseIcon] for OPENSHIFT (`stable-channel`), else [kReleaseIcon],
/// null included. Keys on `stable-channel`, never on `openshift`: layered
/// operator GAs carry `openshift` too.
IconData releaseIconOf(ReleaseProject? project) =>
    project?.tag == 'stable-channel' ? kOcpReleaseIcon : kReleaseIcon;
