import 'package:flutter_test/flutter_test.dart';
import 'package:quizzeo/engagement/dates.dart';
import 'package:quizzeo/engagement/paris_day.dart';

void main() {
  group('parisDayOf (instants UTC, indépendant du fuseau du test)', () {
    test('hiver (UTC+1) : 23 h 30 UTC = lendemain à Paris', () {
      final d = parisDayOf(DateTime.utc(2026, 11, 30, 23, 30));
      expect(isSameDay(d, DateTime(2026, 12, 1)), isTrue);
    });

    test('hiver : 22 h 59 UTC = même jour à Paris', () {
      final d = parisDayOf(DateTime.utc(2026, 11, 30, 22, 59));
      expect(isSameDay(d, DateTime(2026, 11, 30)), isTrue);
    });

    test('été (UTC+2) : 22 h UTC = lendemain à Paris', () {
      final d = parisDayOf(DateTime.utc(2026, 7, 14, 22));
      expect(isSameDay(d, DateTime(2026, 7, 15)), isTrue);
    });

    test('joueur à New York à 20 h (1 h à Paris) : jour de Paris', () {
      // 20 h à New York (UTC-5) le 30 nov. = 1 h UTC le 1er déc.
      final d = parisDayOf(DateTime.utc(2026, 12, 1, 1));
      expect(isSameDay(d, DateTime(2026, 12, 1)), isTrue);
    });

    test('changements d\'heure 2026 : 29 mars et 25 oct. à 1 h UTC', () {
      expect(parisOffset(DateTime.utc(2026, 3, 29, 0, 59)).inHours, 1);
      expect(parisOffset(DateTime.utc(2026, 3, 29, 1)).inHours, 2);
      expect(parisOffset(DateTime.utc(2026, 10, 25, 0, 59)).inHours, 2);
      expect(parisOffset(DateTime.utc(2026, 10, 25, 1)).inHours, 1);
    });
  });

  group('parisDayEnd', () {
    test('hiver : minuit de Paris = 23 h UTC', () {
      expect(parisDayEnd(DateTime.utc(2026, 11, 30, 10)),
          DateTime.utc(2026, 11, 30, 23));
    });

    test('été : minuit de Paris = 22 h UTC', () {
      expect(parisDayEnd(DateTime.utc(2026, 7, 14, 10)),
          DateTime.utc(2026, 7, 14, 22));
    });

    test('jour du passage à l\'heure d\'été : minuit suivant en UTC+2', () {
      // 29 mars 2026, 0 h 30 à Paris (23 h 30 UTC le 28) : fin à 22 h UTC.
      expect(parisDayEnd(DateTime.utc(2026, 3, 28, 23, 30)),
          DateTime.utc(2026, 3, 29, 22));
    });
  });
}
