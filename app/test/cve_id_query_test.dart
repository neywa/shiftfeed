import 'package:flutter_test/flutter_test.dart';
import 'package:shiftfeed/models/cve_id_query.dart';

void main() {
  group('CveIdQuery.parse', () {
    const empty = CveIdQuery.empty();
    const invalid = CveIdQuery.invalid();
    final cases = <String, CveIdQuery>{
      '': empty,
      '  ': empty,
      'cve': empty,
      'CVE-': empty,
      '2026-1234': const CveIdQuery.valid('2026-1234'),
      ' 1234 ': const CveIdQuery.valid('1234'),
      'cve-2026-12': const CveIdQuery.valid('2026-12'),
      'CVE 2026 1234': const CveIdQuery.valid('2026-1234'),
      '2026 1234': const CveIdQuery.valid('2026-1234'),
      'openssl': invalid,
      '2026%': invalid,
      '12_3': invalid,
    };
    cases.forEach((raw, expected) {
      test('"$raw" -> $expected', () {
        expect(CveIdQuery.parse(raw), expected);
      });
    });

    test('a pasted full id keeps every digit', () {
      expect(CveIdQuery.parse('CVE-2026-12345'),
          const CveIdQuery.valid('2026-12345'));
    });
  });

  group('equality', () {
    test('same kind and term are equal, so a reload can be skipped', () {
      expect(CveIdQuery.parse('2026-12 '), CveIdQuery.parse('2026-12'));
      expect(CveIdQuery.parse('2026-12').hashCode,
          CveIdQuery.parse(' 2026-12').hashCode);
    });

    test('different terms or kinds are not', () {
      expect(CveIdQuery.parse('2026-1'),
          isNot(CveIdQuery.parse('2026-12')));
      expect(const CveIdQuery.empty(), isNot(const CveIdQuery.invalid()));
    });
  });
}
