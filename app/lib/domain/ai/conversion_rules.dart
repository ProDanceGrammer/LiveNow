// A conversion between the user's own accounts sent as two bank screenshots:
// money leaves one account (-300 $, maybe with its hryvnia equivalent) and the
// same value arrives in another (+14 000 ₴) within about a day. The model
// pairs the screenshots by their OCR text ONCE; Dart checks every index,
// amount, currency and day before anything is proposed. Pure.

import 'ai_transfer_text.dart' show parseAmountText;
import 'model_prompts.dart' show ModelPrompt, modelSystemPrompt;

/// How far apart the two screenshots of one conversion may be dated.
const kConversionMaxGap = Duration(hours: 36);

/// One conversion the user is asked to confirm: the screenshot that took the
/// money ([outIndex]) and the one that received it ([inIndex]), indexes into
/// the message's photos.
class ConversionProposal {
  const ConversionProposal({
    required this.outIndex,
    required this.inIndex,
    required this.outAmount,
    required this.outCurrency,
    required this.inAmount,
    required this.inCurrency,
    this.at,
  });

  final int outIndex;
  final int inIndex;
  final double outAmount;
  final String outCurrency;
  final double inAmount;
  final String inCurrency;

  /// When it happened (the outgoing screenshot's day, else the incoming one's),
  /// wall-clock ISO text without an offset; null = the message time.
  final String? at;

  /// Units of [inCurrency] per 1 [outCurrency] (14000 / 300 = 46.67).
  double get rate => inAmount / outAmount;

  Map<String, dynamic> toJson() => {
    'out': outIndex,
    'in': inIndex,
    'out_amount': outAmount,
    'out_currency': outCurrency,
    'in_amount': inAmount,
    'in_currency': inCurrency,
    if (at != null) 'at': at,
  };

  static ConversionProposal? fromJson(Object? j) {
    if (j is! Map) return null;
    final oa = (j['out_amount'] as num?)?.toDouble();
    final ia = (j['in_amount'] as num?)?.toDouble();
    final oc = j['out_currency']?.toString();
    final ic = j['in_currency']?.toString();
    if (oa == null || ia == null || oc == null || ic == null) return null;
    return ConversionProposal(
      outIndex: (j['out'] as num?)?.toInt() ?? 0,
      inIndex: (j['in'] as num?)?.toInt() ?? 1,
      outAmount: oa,
      outCurrency: oc,
      inAmount: ia,
      inCurrency: ic,
      at: j['at']?.toString(),
    );
  }
}

/// [screens] = the OCR text of each photo of the message (numbered from 1 in
/// the prompt); [currencies] = the currency codes of the user's accounts.
ModelPrompt conversionPrompt({
  required List<String> screens,
  required List<String> currencies,
  String language = 'Ukrainian',
}) {
  final s = StringBuffer();
  for (var i = 0; i < screens.length; i++) {
    s.writeln('--- Screenshot ${i + 1} ---');
    s.writeln(screens[i].trim());
  }
  return ModelPrompt(
    system: modelSystemPrompt(language: language),
    user:
        'Task: the user sent these bank screenshots in one message. Find pairs '
        'that are ONE conversion or transfer between the user\'s own accounts: '
        'money LEAVES one account (a minus amount) and the same value ARRIVES '
        'in another account (a plus amount) at about the same time (same day or '
        'the next). Example: one screenshot shows -300.00 \$ (and maybe its '
        'hryvnia equivalent 14 000 ₴), another shows +14 000.00 ₴. A purchase '
        'in a shop is NOT a conversion. Each screenshot is used at most once. '
        'Currencies of the user\'s accounts: ${currencies.join(', ')}. Use ISO '
        'codes (USD, EUR, UAH, TRY). Copy the amounts exactly as shown, without '
        'signs. Do not invent; reply an empty list when there is no such pair.\n'
        '$s'
        'Reply {"pairs": [{"out": number, "in": number, "out_amount": number, '
        '"out_currency": "USD", "in_amount": number, "in_currency": "UAH"}]}.',
    schemaName: 'conversion_pairs',
    schema: {
      'type': 'object',
      'additionalProperties': false,
      'required': ['pairs'],
      'properties': {
        'pairs': {
          'type': 'array',
          'items': {
            'type': 'object',
            'additionalProperties': false,
            'required': ['out', 'in', 'out_amount', 'out_currency', 'in_amount', 'in_currency'],
            'properties': {
              'out': {'type': 'integer'},
              'in': {'type': 'integer'},
              'out_amount': {'type': 'number'},
              'out_currency': {'type': 'string'},
              'in_amount': {'type': 'number'},
              'in_currency': {'type': 'string'},
            },
          },
        },
      },
    },
  );
}

/// Every amount printed in [text], also with spaces as thousands separators
/// ("14 000.00", "14 000,00").
List<double> amountsInText(String text) {
  final out = <double>[];
  final spaced = RegExp(r'\d{1,3}(?:[   ]\d{3})+(?:[.,]\d{1,2})?');
  for (final m in spaced.allMatches(text)) {
    final v = parseAmountText(m.group(0)!.replaceAll(RegExp(r'[   ]'), ''));
    if (v != null) out.add(v);
  }
  for (final m in RegExp(r'\d[\d.,]*\d|\d').allMatches(text)) {
    final v = parseAmountText(m.group(0)!);
    if (v != null) out.add(v);
  }
  return out;
}

bool _printed(double amount, List<double> amounts) {
  final tol = amount * 0.001 > 0.01 ? amount * 0.001 : 0.01;
  return amounts.any((v) => (v - amount).abs() <= tol);
}

int? _index(Object? v, int count) {
  final n = v is num ? v.round() : int.tryParse('$v');
  return n != null && n >= 1 && n <= count ? n - 1 : null;
}

/// The model's pairs that survive the checks: both indexes valid and
/// different, every screenshot used once, positive amounts that are PRINTED on
/// their own screenshot, currencies among [currencies], and (when both days
/// are known, [dates] parallel to [screens]) at most [kConversionMaxGap]
/// apart. [isoLocal] formats a reading's date for [ConversionProposal.at].
List<ConversionProposal> parseConversionPairs(
  Map<String, dynamic> json, {
  required List<String> screens,
  required List<DateTime?> dates,
  required Set<String> currencies,
  required String Function(DateTime) isoLocal,
}) {
  final out = <ConversionProposal>[];
  final used = <int>{};
  final list = json['pairs'];
  if (list is! List) return out;
  final known = {for (final c in currencies) c.toUpperCase()};
  for (final e in list) {
    if (e is! Map) continue;
    final o = _index(e['out'], screens.length);
    final i = _index(e['in'], screens.length);
    if (o == null || i == null || o == i || used.contains(o) || used.contains(i)) continue;
    final oa = (e['out_amount'] as num?)?.toDouble().abs();
    final ia = (e['in_amount'] as num?)?.toDouble().abs();
    final oc = '${e['out_currency'] ?? ''}'.trim().toUpperCase();
    final ic = '${e['in_currency'] ?? ''}'.trim().toUpperCase();
    if (oa == null || ia == null || oa <= 0 || ia <= 0) continue;
    if (!known.contains(oc) || !known.contains(ic)) continue;
    if (!_printed(oa, amountsInText(screens[o])) || !_printed(ia, amountsInText(screens[i]))) {
      continue;
    }
    final dOut = o < dates.length ? dates[o] : null;
    final dIn = i < dates.length ? dates[i] : null;
    if (dOut != null && dIn != null && dOut.difference(dIn).abs() > kConversionMaxGap) continue;
    final day = dOut ?? dIn;
    used
      ..add(o)
      ..add(i);
    out.add(
      ConversionProposal(
        outIndex: o,
        inIndex: i,
        outAmount: oa,
        outCurrency: oc,
        inAmount: ia,
        inCurrency: ic,
        at: day == null ? null : isoLocal(day),
      ),
    );
  }
  return out;
}
