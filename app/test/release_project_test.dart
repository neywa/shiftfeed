// The releases screen's project table: pill order and row labels.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/article.dart';
import 'package:shiftfeed/models/release_project.dart';

Article _article(List<String> tags) => Article(
  id: 'a',
  title: 't',
  url: 'https://example.com/${tags.join('-')}',
  source: 'GitHub Releases',
  tags: tags,
  createdAt: DateTime.utc(2026, 12, 1),
);

void main() {
  test('the table order is the pill order', () {
    expect(
      [for (final p in kReleaseProjects) (p.label, p.tag)],
      [
        ('ALL', null),
        ('OPENSHIFT', 'stable-channel'),
        ('ARGO CD', 'argocd'),
        ('TEKTON', 'tekton'),
        ('ISTIO', 'istio'),
        ('QUAY', 'quay'),
        ('OPERATOR SDK', 'sdk'),
        ('ROSA', 'rosa'),
        ('OPERATORS', 'layered-release'),
      ],
    );
  });

  group('releaseProjectOf', () {
    // The tags github_releases.py actually emits for each repo.
    const github = {
      'argocd': ['release', 'gitops', 'argocd'],
      'tekton': ['release', 'tekton', 'cicd'],
      'istio': ['release', 'istio', 'servicemesh'],
      'quay': ['release', 'quay', 'registry'],
      'sdk': ['release', 'operators', 'sdk'],
      'rosa': ['release', 'rosa', 'cloud'],
    };
    for (final entry in github.entries) {
      test('a ${entry.key} release', () {
        expect(releaseProjectOf(_article(entry.value))?.tag, entry.key);
      });
    }

    test('a layered-operator GA is OPERATORS', () {
      final p = releaseProjectOf(
        _article([
          'layered-release',
          'openshift',
          'layered-product',
          'red-hat-openshift-gitops',
          'gitops',
        ]),
      );
      expect(p?.label, 'OPERATORS');
    });

    // The tags ocp_versions.py puts on a stable promotion and on a new
    // stable channel. `openshift` alone (above) is not OPENSHIFT.
    for (final tags in [
      ['release', 'openshift', 'ocp-4.20', 'stable-channel', 'update'],
      ['release', 'openshift', 'ocp-4.21', 'stable-channel'],
    ]) {
      test('an OCP promotion is OPENSHIFT (${tags.last})', () {
        expect(releaseProjectOf(_article(tags))?.label, 'OPENSHIFT');
      });
    }

    test('neither: null, never a guess', () {
      expect(releaseProjectOf(_article(['release', 'blog'])), isNull);
      expect(releaseProjectOf(_article(const [])), isNull);
    });
  });

  group('releaseIconOf', () {
    IconData iconFor(List<String> tags) =>
        releaseIconOf(releaseProjectOf(_article(tags)));

    test('a stable promotion is layers', () {
      expect(
        iconFor([
          'release',
          'openshift',
          'ocp-4.20',
          'stable-channel',
          'update',
        ]),
        kOcpReleaseIcon,
      );
    });

    test('a new stable channel is layers', () {
      expect(
        iconFor(['release', 'openshift', 'ocp-4.21', 'stable-channel']),
        kOcpReleaseIcon,
      );
    });

    test('a layered-operator GA carrying openshift is the rocket', () {
      expect(
        iconFor([
          'layered-release',
          'openshift',
          'layered-product',
          'red-hat-openshift-gitops',
          'gitops',
        ]),
        kReleaseIcon,
      );
    });

    test('a GitHub release is the rocket', () {
      expect(iconFor(['release', 'istio', 'servicemesh']), kReleaseIcon);
    });

    test('no project is the rocket', () {
      expect(releaseIconOf(null), kReleaseIcon);
    });

    test('the constants are the sidebar icons', () {
      expect(kOcpReleaseIcon, Icons.layers);
      expect(kReleaseIcon, Icons.rocket_launch);
    });
  });
}
