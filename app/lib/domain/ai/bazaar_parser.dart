import 'unit_normalizer.dart' show UnitKind, foldText;

// Bazaar note parser (spec 5.B): an iOS Notes checklist, paid in cash.
//   - [x] Кабачки 65/30=2,167   total 65, price 30 per kg, quantity 2.167
//   - [x] Морква 20             price 20 per kg, quantity 1
//   - [ ] Груші 80              not bought: ignored
//   - [x] Зелень 20             herbs are a Piece: price 20, quantity 1
// Pure; money math stays in code.

class BazaarItem {
  const BazaarItem({
    required this.name,
    required this.unit,
    required this.quantity,
    required this.unitPrice,
    required this.total,
    this.flags = const [],
  });

  final String name;

  /// kilograms, or pieces for herbs.
  final UnitKind unit;
  final double quantity;
  final double unitPrice;
  final double total;

  /// `herb`, `qty_mismatch` (T/P differs from the written quantity: the
  /// quantity became T/P, the paid total is kept), `qty_computed`.
  final List<String> flags;
}

class BazaarNote {
  const BazaarNote(
    this.items,
    this.ignored,
    this.unparsed, {
    this.date,
    this.marker,
  });
  final List<BazaarItem> items;

  /// The first date header of the note (`22.10.2026`), as a plain local date
  /// (year, month, day; no time). Null when the note names no date.
  final DateTime? date;

  /// The first text line before the items (`базар`): the name of the actions
  /// the purchase belongs to. Null when there is none.
  final String? marker;

  /// Names of the unchecked `[ ]` lines.
  final List<String> ignored;

  /// Checked lines without a readable price: ask the user.
  final List<String> unparsed;

  double get total =>
      ((items.fold(0.0, (a, i) => a + i.total)) * 100).round() / 100;
}

final _checkbox = RegExp(r'^\s*(?:[-*•]\s*)?\[\s*([xXхХ✓✔]?)\s*\]\s*(.+?)\s*$');
const _n = r'(\d+(?:[.,]\d+)?)';
final _item = RegExp('^(.*?)\\s+$_n\\s*(?:/\\s*$_n\\s*(?:=\\s*$_n)?)?\\s*\$');
const _herbs = [
  'зелен', 'кріп', 'кроп', 'укроп', 'петрушк', 'кінз', 'кинз', 'базилік',
  'базилик', "м'ят", 'мят', 'коріандр', 'кориандр',
];

double _d(String s) => double.parse(s.replaceAll(',', '.'));

bool _isHerb(String name) {
  final f = foldText(name);
  return _herbs.any(f.contains);
}

// A date header: 22.10.2026, 22.10.26, 22/10/2026, 22-10-2026, 2026-10-22, or
// 22.10 (the year from [now]).
final _dmy = RegExp(r'(?<!\d)(\d{1,2})[./-](\d{1,2})(?:[./-](\d{4}|\d{2}))?(?!\d)');
final _ymd = RegExp(r'(?<!\d)(\d{4})-(\d{1,2})-(\d{1,2})(?!\d)');

/// The date a header line names, as a plain local date, or null. A date
/// without a year takes [now]'s year, or the year before when that day would
/// be more than a week after [now] (a note is written after the shopping).
DateTime? bazaarHeaderDate(String line, {DateTime? now}) {
  DateTime? valid(int y, int m, int d) {
    if (m < 1 || m > 12 || d < 1 || d > 31) return null;
    final dt = DateTime(y, m, d);
    return dt.month == m && dt.day == d ? dt : null;
  }

  final iso = _ymd.firstMatch(line);
  if (iso != null) {
    return valid(int.parse(iso[1]!), int.parse(iso[2]!), int.parse(iso[3]!));
  }
  final m = _dmy.firstMatch(line);
  if (m == null) return null;
  final d = int.parse(m[1]!), mo = int.parse(m[2]!);
  final yText = m[3];
  if (yText != null) {
    final y = int.parse(yText);
    return valid(yText.length == 2 ? 2000 + y : y, mo, d);
  }
  final ref = now ?? DateTime.now();
  final guess = valid(ref.year, mo, d);
  if (guess == null) return null;
  return guess.isAfter(ref.add(const Duration(days: 7)))
      ? valid(ref.year - 1, mo, d)
      : guess;
}

/// One date's part of a bazaar note: its date (null for the items before any
/// date header) and the note text of that part alone, ready to be parsed.
class BazaarSection {
  const BazaarSection(this.date, this.text);
  final DateTime? date;
  final String text;
}

/// Splits a note into one part per date header. Every part repeats the
/// note's marker line (`базар`), then its own date line and checklist lines.
/// A part without checklist lines is dropped; a note without dates is one
/// part (its whole text).
List<BazaarSection> splitBazaarNote(String text, {DateTime? now}) {
  final lines = text.split(RegExp(r'\r?\n'));
  String? marker;
  final parts = <({DateTime? date, String? header, List<String> items})>[];
  for (final line in lines) {
    if (_checkbox.hasMatch(line)) {
      if (parts.isEmpty) parts.add((date: null, header: null, items: []));
      parts.last.items.add(line);
      continue;
    }
    final t = line.trim();
    if (t.isEmpty) continue;
    final date = bazaarHeaderDate(t, now: now);
    if (date != null) {
      parts.add((date: date, header: t, items: []));
    } else if (marker == null && parts.isEmpty) {
      marker = t;
    }
  }
  final kept = parts.where((p) => p.items.isNotEmpty).toList();
  if (kept.length <= 1) {
    return [BazaarSection(kept.firstOrNull?.date, text)];
  }
  return [
    for (final p in kept)
      BazaarSection(
        p.date,
        [?marker, ?p.header, ...p.items].join('\n'),
      ),
  ];
}

BazaarNote parseBazaarNote(String text, {DateTime? now}) {
  final items = <BazaarItem>[];
  final ignored = <String>[];
  final unparsed = <String>[];
  DateTime? date;
  String? marker;
  for (final line in text.split(RegExp(r'\r?\n'))) {
    final box = _checkbox.firstMatch(line);
    if (box == null) {
      final t = line.trim();
      if (t.isEmpty) continue;
      final d = bazaarHeaderDate(t, now: now);
      if (d != null) {
        date ??= d;
      } else if (marker == null && date == null && items.isEmpty) {
        marker = t;
      }
      continue;
    }
    final body = box[2]!;
    if (box[1]!.isEmpty) {
      ignored.add(body);
      continue;
    }
    final m = _item.firstMatch(body);
    if (m == null) {
      unparsed.add(body);
      continue;
    }
    final name = m[1]!.trim();
    final first = _d(m[2]!);
    final flags = <String>[];
    final herb = _isHerb(name);
    if (herb) flags.add('herb');
    var price = first;
    var qty = 1.0;
    var total = first;
    if (m[3] != null) {
      price = _d(m[3]!);
      if (price <= 0) {
        unparsed.add(body);
        continue;
      }
      total = first;
      final computed = total / price;
      if (m[4] == null) {
        qty = computed;
        flags.add('qty_computed');
      } else {
        qty = _d(m[4]!);
        final tol = qty * 0.01 > 0.01 ? qty * 0.01 : 0.01;
        if ((computed - qty).abs() > tol) {
          qty = computed;
          flags.add('qty_mismatch');
        }
      }
    }
    items.add(
      BazaarItem(
        name: name,
        unit: herb ? UnitKind.pieces : UnitKind.kilograms,
        quantity: qty,
        unitPrice: price,
        total: total,
        flags: flags,
      ),
    );
  }
  return BazaarNote(items, ignored, unparsed, date: date, marker: marker);
}
