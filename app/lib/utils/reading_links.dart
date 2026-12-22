import 'package:flutter/material.dart';

/// A reading link: a website the app points people to.
class ReadingLink {
  final String label;
  final String url;

  /// The leading icon in the desktop left panel's LINKS block. Settings
  /// draws its own icon and ignores this.
  final IconData icon;

  const ReadingLink(this.label, this.url, this.icon);
}

/// The reading links, in display order. The one copy: the phone's Settings
/// screen (its Links card) and the desktop left panel's LINKS block
/// ([LeftPanelLinks]) both read it, so the two can't drift.
const kReadingLinks = <ReadingLink>[
  ReadingLink(
    'OpenShift Documentation',
    // docs.openshift.com now redirects to the general Red Hat docs home.
    'https://docs.redhat.com/en/documentation/openshift_container_platform',
    Icons.menu_book_outlined,
  ),
  ReadingLink(
    'Red Hat Blog',
    'https://www.redhat.com/en/blog',
    Icons.article_outlined,
  ),
];
