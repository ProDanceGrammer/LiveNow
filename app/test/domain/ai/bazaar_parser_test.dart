import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/domain/ai/bazaar_parser.dart';
import 'package:livenow/domain/ai/unit_normalizer.dart';

void main() {
  const note = '''
Базар 12.10
- [x] Кабачки 65/30=2,167
- [x] Морква 20
- [ ] Груші 80
- [x] Зелень 20
- [x] Банани 200/100=2
- [x] Помідори
''';

  BazaarItem item(BazaarNote n, String name) =>
      n.items.firstWhere((i) => i.name == name);

  test('B sample note: bought items, ignored items, unparsed lines', () {
    final n = parseBazaarNote(note);
    expect(n.items.map((i) => i.name), ['Кабачки', 'Морква', 'Зелень', 'Банани']);
    expect(n.ignored, ['Груші 80']);
    expect(n.unparsed, ['Помідори']);
  });

  test('B "Name T/P=Q": total T, price P per kg, quantity Q', () {
    final i = item(parseBazaarNote(note), 'Кабачки');
    expect(i.unit, UnitKind.kilograms);
    expect(i.total, 65);
    expect(i.unitPrice, 30);
    expect(i.quantity, closeTo(2.167, 1e-9));
    expect(i.flags, isNot(contains('qty_mismatch')));
  });

  test('B "Name N" is N per kg, quantity 1', () {
    final i = item(parseBazaarNote(note), 'Морква');
    expect(i.unitPrice, 20);
    expect(i.quantity, 1);
    expect(i.total, 20);
    expect(i.unit, UnitKind.kilograms);
  });

  test('B herbs are always a Piece: price N, quantity 1', () {
    final i = item(parseBazaarNote(note), 'Зелень');
    expect(i.unit, UnitKind.pieces);
    expect(i.unitPrice, 20);
    expect(i.quantity, 1);
    expect(i.flags, contains('herb'));
  });

  test('B "Банани 200/100=2" means price 100 per kg, quantity 2', () {
    final i = item(parseBazaarNote(note), 'Банани');
    expect(i.unitPrice, 100);
    expect(i.quantity, 2);
    expect(i.total, 200);
  });

  test('B a quantity that does not match T/P is corrected and flagged', () {
    final i = parseBazaarNote('- [x] Вишня 90/30=2').items.single;
    expect(i.quantity, closeTo(3, 1e-9));
    expect(i.total, 90);
    expect(i.flags, contains('qty_mismatch'));
  });

  test('B missing =Q is computed from T/P', () {
    final i = parseBazaarNote('- [x] Сливи 45/30').items.single;
    expect(i.quantity, closeTo(1.5, 1e-9));
    expect(i.flags, contains('qty_computed'));
  });

  test('B Cyrillic x and a plain bullet-less checkbox are accepted', () {
    final n = parseBazaarNote('[х] Цибуля 12,5\n[ ] Часник 30');
    expect(n.items.single.unitPrice, 12.5);
    expect(n.ignored, ['Часник 30']);
  });

  test('B note total is the sum of the paid totals', () {
    expect(parseBazaarNote(note).total, 65 + 20 + 20 + 200);
  });

  group('dates and marker', () {
    const twoDays = 'базар\n22.10.2026\n- [x] Огірки 15/20=0,75\n- [x] Огірки 10/10=1\n'
        '- [x] Помідори 50/50=1\n- [x] Сир 155\n- [x] Банани 200\n- [x] Сир 170\n'
        '- [x] Зелень 207\n\n26.11.2026\n- [x] Огірки 40/30=1,333\n'
        '- [x] Помідори 30/30=1\n- [x] Перець 50/50=1\n- [x] Банани 50/65=0,769';

    test('header dates in the usual spellings', () {
      final now = DateTime(2026, 12, 11);
      expect(bazaarHeaderDate('22.10.2026'), DateTime(2026, 10, 22));
      expect(bazaarHeaderDate('22.10.26'), DateTime(2026, 10, 22));
      expect(bazaarHeaderDate('22/10/2026'), DateTime(2026, 10, 22));
      expect(bazaarHeaderDate('2026-10-22'), DateTime(2026, 10, 22));
      expect(bazaarHeaderDate('базар 26.11.2026:'), DateTime(2026, 11, 26));
      // No year: this year, or last year when it would be in the future.
      expect(bazaarHeaderDate('22.10', now: now), DateTime(2026, 10, 22));
      expect(bazaarHeaderDate('25.12', now: now), DateTime(2025, 12, 25));
      expect(bazaarHeaderDate('31.02.2026'), isNull);
      expect(bazaarHeaderDate('базар'), isNull);
    });

    test('a note keeps its first date and its marker line', () {
      final n = parseBazaarNote(twoDays);
      expect(n.marker, 'базар');
      expect(n.date, DateTime(2026, 10, 22));
      expect(n.items, hasLength(11), reason: 'parsing alone still reads every line');
      expect(parseBazaarNote('- [x] Морква 20').date, isNull);
      expect(parseBazaarNote('- [x] Морква 20').marker, isNull);
    });

    test('split: one part per date, each with the marker and its own lines', () {
      final parts = splitBazaarNote(twoDays);
      expect(parts.map((p) => p.date), [DateTime(2026, 10, 22), DateTime(2026, 11, 26)]);
      final first = parseBazaarNote(parts[0].text);
      final second = parseBazaarNote(parts[1].text);
      expect(first.marker, 'базар');
      expect(first.date, DateTime(2026, 10, 22));
      expect(first.items.map((i) => i.name), ['Огірки', 'Огірки', 'Помідори', 'Сир', 'Банани', 'Сир', 'Зелень']);
      expect(second.marker, 'базар');
      expect(second.date, DateTime(2026, 11, 26));
      expect(second.items.map((i) => i.name), ['Огірки', 'Помідори', 'Перець', 'Банани']);
      // A part is never split again.
      expect(splitBazaarNote(parts[1].text), hasLength(1));
    });

    test('split: no dates or one date = the note itself; empty dates dropped', () {
      expect(splitBazaarNote('- [x] Морква 20').single.text, '- [x] Морква 20');
      expect(splitBazaarNote('- [x] Морква 20').single.date, isNull);
      const one = '22.10.2026\n- [x] Морква 20\n26.11.2026\n';
      final parts = splitBazaarNote(one);
      expect(parts.single.text, one);
      expect(parts.single.date, DateTime(2026, 10, 22));
    });
  });
}

