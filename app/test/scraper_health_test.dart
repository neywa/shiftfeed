import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/scraper_health.dart';

void main() {
  final now = DateTime.utc(2026, 12, 5, 7);
  DateTime ago(Duration d) => now.subtract(d);

  group('scraperHealthFor buckets', () {
    final cases = <Duration, ScraperHealth>{
      Duration.zero: ScraperHealth.ok,
      const Duration(minutes: 119): ScraperHealth.ok,
      const Duration(minutes: 120): ScraperHealth.delayed,
      const Duration(minutes: 239): ScraperHealth.delayed,
      const Duration(minutes: 240): ScraperHealth.issue,
      const Duration(hours: 14): ScraperHealth.issue,
    };
    cases.forEach((age, expected) {
      test('${age.inMinutes}m → ${expected.name}', () {
        expect(scraperHealthFor(ago(age), now), expected);
      });
    });

    test('null → unknown', () {
      expect(scraperHealthFor(null, now), ScraperHealth.unknown);
    });

    test('future timestamp (clock skew) → ok, age clamped to zero', () {
      final future = now.add(const Duration(minutes: 5));
      expect(scraperHealthFor(future, now), ScraperHealth.ok);
      expect(scraperAge(future, now), Duration.zero);
    });
  });

  test('regression: health is derived from now, not stored at fetch time',
      () {
    final lastRun = now.subtract(const Duration(minutes: 10));
    expect(scraperHealthFor(lastRun, now), ScraperHealth.ok);
    final later = now.add(const Duration(hours: 14));
    expect(scraperHealthFor(lastRun, later), ScraperHealth.issue);
    expect(scraperStatusDetail(lastRun, later), startsWith('Last scraped 14h'));
  });

  test('the labels speak only of the scraper', () {
    expect(
      {for (final h in ScraperHealth.values) h: scraperHealthLabel(h)},
      {
        ScraperHealth.ok: 'SCRAPER ON TIME',
        ScraperHealth.delayed: 'SCRAPER DELAYED',
        ScraperHealth.issue: 'SCRAPER ISSUE',
        ScraperHealth.unknown: 'STATUS UNKNOWN',
      },
    );
  });

  group('scraperStatusDetail', () {
    test('under 60m uses minutes', () {
      expect(
        scraperStatusDetail(ago(const Duration(minutes: 59)), now),
        'Last scraped 59m ago · runs every 60 min',
      );
    });
    test('60m and over uses hours', () {
      expect(
        scraperStatusDetail(ago(const Duration(minutes: 60)), now),
        'Last scraped 1h ago · runs every 60 min',
      );
    });
    test('null', () {
      expect(scraperStatusDetail(null, now),
          'Unable to determine last scrape time');
    });
    test('future timestamp shows 0m, not negative', () {
      expect(
        scraperStatusDetail(now.add(const Duration(minutes: 3)), now),
        'Last scraped 0m ago · runs every 60 min',
      );
    });
  });

  test('label and detail never disagree across a sweep of ages', () {
    final re = RegExp(r'Last scraped (\d+)([mh]) ago');
    for (var m = 0; m <= 600; m++) {
      final lastRun = ago(Duration(minutes: m));
      final health = scraperHealthFor(lastRun, now);
      final match = re.firstMatch(scraperStatusDetail(lastRun, now))!;
      final n = int.parse(match.group(1)!);
      // Hours are floored, so "1h" means 60–119 min.
      final shownMinutes = match.group(2) == 'm' ? n : n * 60;
      final shown = Duration(minutes: shownMinutes);
      switch (health) {
        case ScraperHealth.ok:
          expect(shown < kScraperOkMaxAge, isTrue, reason: '$m min');
        case ScraperHealth.delayed:
          expect(shown >= kScraperOkMaxAge && shown < kScraperDelayedMaxAge,
              isTrue,
              reason: '$m min');
        case ScraperHealth.issue:
          expect(shown >= kScraperDelayedMaxAge, isTrue, reason: '$m min');
        case ScraperHealth.unknown:
          fail('unknown with a non-null lastRun at $m min');
      }
    }
  });

  group('mergeLastRun', () {
    final held = DateTime.utc(2026, 12, 5, 6);
    test('failed fetch keeps held', () {
      expect(mergeLastRun(held, null), held);
    });
    test('older fetch keeps held', () {
      expect(mergeLastRun(held, held.subtract(const Duration(hours: 1))), held);
    });
    test('newer fetch replaces held', () {
      final newer = held.add(const Duration(hours: 1));
      expect(mergeLastRun(held, newer), newer);
    });
    test('nothing held and failed fetch stays null', () {
      expect(mergeLastRun(null, null), isNull);
    });
  });

  group('ScraperStatusPoller', () {
    late DateTime clock;
    late int calls;
    late DateTime? Function() result;
    late ScraperStatusPoller poller;

    setUp(() {
      clock = now;
      calls = 0;
      result = () => now.subtract(const Duration(minutes: 5));
      poller = ScraperStatusPoller(
        fetch: () async {
          calls++;
          return result();
        },
        clock: () => clock,
      );
    });

    test('throttles a second refresh within 60 s', () async {
      expect(await poller.refresh(), isTrue);
      clock = clock.add(const Duration(seconds: 59));
      expect(await poller.refresh(), isFalse);
      expect(calls, 1);
      clock = clock.add(const Duration(seconds: 1));
      expect(await poller.refresh(), isTrue);
      expect(calls, 2);
    });

    test('concurrent refreshes fetch once', () async {
      final gate = Completer<DateTime?>();
      final p = ScraperStatusPoller(
        fetch: () {
          calls++;
          return gate.future;
        },
        clock: () => clock,
      );
      final a = p.refresh();
      final b = p.refresh();
      gate.complete(now);
      expect(await a, isTrue);
      expect(await b, isFalse);
      expect(calls, 1);
    });

    test('refetchDue at 10 min, not before', () async {
      expect(poller.refetchDue, isTrue);
      await poller.refresh();
      clock = clock.add(const Duration(minutes: 9));
      expect(poller.refetchDue, isFalse);
      clock = clock.add(const Duration(minutes: 1));
      expect(poller.refetchDue, isTrue);
    });

    test('failed refetch keeps lastRun; health degrades with time alone',
        () async {
      await poller.refresh();
      final good = poller.lastRun;
      expect(good, isNotNull);

      result = () => null;
      clock = clock.add(const Duration(minutes: 30));
      expect(await poller.refresh(), isTrue);
      expect(poller.lastRun, good);
      expect(scraperHealthFor(poller.lastRun, clock), ScraperHealth.ok);

      clock = clock.add(const Duration(hours: 2));
      await poller.refresh();
      expect(poller.lastRun, good);
      expect(scraperHealthFor(poller.lastRun, clock), ScraperHealth.delayed);

      clock = clock.add(const Duration(hours: 2));
      await poller.refresh();
      expect(scraperHealthFor(poller.lastRun, clock), ScraperHealth.issue);
    });

    test('a hung fetch times out and releases the in-flight guard', () async {
      var hung = true;
      final p = ScraperStatusPoller(
        fetch: () {
          calls++;
          return hung ? Completer<DateTime?>().future : Future.value(now);
        },
        clock: () => clock,
        fetchTimeout: const Duration(milliseconds: 20),
      );
      expect(await p.refresh(), isTrue); // completes via the timeout
      expect(p.lastRun, isNull);

      hung = false;
      clock = clock.add(kScraperStatusMinFetchGap);
      expect(await p.refresh(), isTrue);
      expect(calls, 2);
      expect(p.lastRun, now);
    });

    test('while hung, other refreshes are refused, then allowed after',
        () async {
      final p = ScraperStatusPoller(
        fetch: () {
          calls++;
          return Completer<DateTime?>().future;
        },
        clock: () => clock,
        fetchTimeout: const Duration(milliseconds: 20),
      );
      final first = p.refresh();
      clock = clock.add(kScraperStatusMinFetchGap);
      expect(await p.refresh(), isFalse); // in flight
      await first;
      expect(await p.refresh(), isTrue);
      expect(calls, 2);
    });

    test('a throwing fetch keeps lastRun and releases the guard', () async {
      await poller.refresh();
      final good = poller.lastRun;

      result = () => throw StateError('boom');
      clock = clock.add(kScraperStatusMinFetchGap);
      expect(await poller.refresh(), isTrue); // no exception escapes
      expect(poller.lastRun, good);

      result = () => now;
      clock = clock.add(kScraperStatusMinFetchGap);
      expect(await poller.refresh(), isTrue);
      expect(calls, 3);
      expect(poller.lastRun, now);
    });

    test('never-fetched stays unknown on failure', () async {
      result = () => null;
      await poller.refresh();
      expect(poller.lastRun, isNull);
      expect(scraperHealthFor(poller.lastRun, clock), ScraperHealth.unknown);
    });
  });
}
