import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/domain/ai/conversion_rules.dart';

// Invented screenshot texts (never real OCR dumps in this public repo).
const _usdOut = 'Обмін валюти\n18 листопада 2026, 22:18\n-300.00 \$\n≈ 14 000.00 ₴\nЗалишок\n120.00 \$';
const _uahIn = 'Поповнення з доларового рахунку\n18 листопада 2026, 22:18\n14 000.00 ₴\nЗалишок\n20 500.00 ₴';
const _receipt = 'BIM\nEKMEK 64,00\nTOPLAM 64,00';

void main() {
  final screens = [_usdOut, _uahIn, _receipt];
  final day = DateTime(2026, 11, 18, 22, 18);
  String iso(DateTime d) => d.toIso8601String().substring(0, 19);

  List<ConversionProposal> parse(
    List<Map<String, dynamic>> pairs, {
    List<DateTime?>? dates,
    Set<String> currencies = const {'USD', 'UAH', 'TRY'},
  }) => parseConversionPairs(
    {'pairs': pairs},
    screens: screens,
    dates: dates ?? [day, day, null],
    currencies: currencies,
    isoLocal: iso,
  );

  Map<String, dynamic> pair({
    int out = 1,
    int inn = 2,
    double oa = 300,
    String oc = 'USD',
    double ia = 14000,
    String ic = 'UAH',
  }) => {
    'out': out,
    'in': inn,
    'out_amount': oa,
    'out_currency': oc,
    'in_amount': ia,
    'in_currency': ic,
  };

  test('amounts with spaces as thousands separators are read', () {
    expect(amountsInText(_uahIn), containsAll([14000.0, 20500.0]));
    expect(amountsInText(_usdOut), containsAll([300.0, 14000.0, 120.0]));
  });

  test('a checked pair: indexes, amounts, currencies, day, rate', () {
    final c = parse([pair()]).single;
    expect((c.outIndex, c.inIndex), (0, 1));
    expect((c.outAmount, c.outCurrency, c.inAmount, c.inCurrency), (300.0, 'USD', 14000.0, 'UAH'));
    expect(c.at, '2026-11-18T22:18:00');
    expect(c.rate, closeTo(46.67, 0.01));
    final back = ConversionProposal.fromJson(c.toJson())!;
    expect((back.outIndex, back.inIndex, back.inAmount, back.at), (0, 1, 14000.0, c.at));
  });

  test('refused: an amount not printed, an unknown currency, bad indexes', () {
    expect(parse([pair(ia: 15000)]), isEmpty, reason: '15000 is on no screenshot');
    expect(parse([pair(oc: 'GBP')]), isEmpty, reason: 'no GBP account');
    expect(parse([pair(out: 2, inn: 2)]), isEmpty, reason: 'one screenshot twice');
    expect(parse([pair(out: 9)]), isEmpty, reason: 'no screenshot 9');
    expect(parse([pair(ia: -14000, oa: -300)]).single.inAmount, 14000, reason: 'signs are dropped');
  });

  test('refused: the two days are more than 36 h apart; one day unknown is fine', () {
    expect(parse([pair()], dates: [day, day.add(const Duration(days: 3)), null]), isEmpty);
    expect(parse([pair()], dates: [null, day, null]).single.at, '2026-11-18T22:18:00');
    expect(parse([pair()], dates: [null, null, null]).single.at, isNull);
  });

  test('each screenshot is used once', () {
    expect(parse([pair(), pair()]), hasLength(1));
  });
}
