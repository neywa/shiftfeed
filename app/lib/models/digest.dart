class Digest {
  final String id;
  final DateTime digestDate;
  final String summary;
  final List<Map<String, String>> topArticles;
  final DateTime generatedAt;

  const Digest({
    required this.id,
    required this.digestDate,
    required this.summary,
    required this.topArticles,
    required this.generatedAt,
  });

  factory Digest.fromJson(Map<String, dynamic> json) {
    return Digest(
      id: json['id'] as String,
      digestDate: DateTime.parse(json['digest_date'] as String),
      summary: json['summary'] as String,
      // Null reads as no links, and a null value inside a link as absent,
      // never as the text "null".
      topArticles: [
        for (final a in (json['top_articles'] as List?) ?? const [])
          {
            for (final MapEntry(:key, :value) in (a as Map).entries)
              if (value != null) key.toString(): value.toString(),
          },
      ],
      generatedAt: DateTime.parse(json['generated_at'] as String).toLocal(),
    );
  }
}

/// One page of briefings, newest first (`ArticleRepository.fetchDigests`).
///
/// [hasMore] and [nextBefore] come from the rows the server returned, not
/// from [digests]: a row that doesn't parse is left out of [digests], and
/// must neither end the paging nor make the next page repeat this one.
class DigestPage {
  final List<Digest> digests;

  /// The server returned a full page, so there may be older briefings.
  final bool hasMore;

  /// The `before` of the next page: this page's oldest date. Null only when
  /// [hasMore] is false.
  final DateTime? nextBefore;

  const DigestPage({
    required this.digests,
    required this.hasMore,
    required this.nextBefore,
  });
}
