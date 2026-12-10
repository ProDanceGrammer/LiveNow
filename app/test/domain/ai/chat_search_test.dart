import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/ai/ai_protocol.dart';
import 'package:livenow/domain/ai/chat_search.dart';
import 'package:livenow/domain/postpone_rules.dart';

AiMessage _m(
  String id,
  String kind,
  String body, {
  Map<String, Object?> json = const {},
  String at = '2026-11-10T10:00:00.000000Z',
  String thread = 'T',
}) => AiMessage(
  id: id,
  threadId: thread,
  role: AiRole.assistant,
  kind: kind,
  body: body,
  contentJson: jsonEncode(json),
  jobId: null,
  createdAt: at,
  updatedAt: at,
);

/// A draft of the BIM receipt, sent on 23 Nov about a purchase of 9 Nov.
final _draft = _m(
  'draft',
  AiMessageKind.draft,
  'Чернетка чека BIM',
  at: '2026-11-23T18:42:50.000000Z',
  json: {
    'v': 1,
    'at': '2026-11-09T17:15:00.000Z',
    'merchant': 'BIM BIRLESIK MAGAZALAR',
    'lines': [
      {'index': 0, 'raw': 'KETÇAP 460G HEINZ', 'name': 'Кетчуп Heinz', 'category_id': 'c1',
        'category_name': 'Соуси', 'amount': 137.0, 'unit_price': 137.0},
      {'index': 1, 'name': 'NUGA BAR', 'new_category': 'Батончики', 'amount': 59.0},
    ],
    'source': {'ocr_text': 'ZUBEYDE secret OCR words'},
    'overrides': {'note': 'overridden thing'},
    'candidates': [{'name': 'Морозиво'}],
  },
);

void main() {
  setUpAll(initPostponeTimeZoneData);

  group('ChatSearchDoc', () {
    test('a draft is found by merchant, printed and translated names, categories, amounts', () {
      final d = chatSearchDocOf(_draft)!;
      for (final q in ['BIM', 'heinz', 'кетчуп', 'соуси', 'Батончики', '137', '59']) {
        expect(searchChatDocs([d], q), hasLength(1), reason: q);
      }
      expect(d.receiptAt, DateTime.utc(2026, 11, 9, 17, 15));
    });

    test('ids, bookkeeping, offered candidates and the raw OCR are not searched', () {
      final d = chatSearchDocOf(_draft)!;
      for (final q in ['c1', 'ZUBEYDE', 'overridden', 'Морозиво']) {
        expect(searchChatDocs([d], q), isEmpty, reason: q);
      }
    });

    test('a question: its text and the answer, not every offered option', () {
      final q = chatSearchDocOf(
        _m('q', AiMessageKind.question, 'Потрібна ваша відповідь:', json: {
          'questions': [
            {'id': 'cat:3', 'text': 'Яка категорія для «Сир»?', 'options': ['Молочка', 'Делікатеси'],
              'option_ids': ['x', 'y'], 'answer': 'Делікатеси'},
          ],
        }),
      )!;
      expect(searchChatDocs([q], 'сир'), hasLength(1));
      expect(searchChatDocs([q], 'делікатеси'), hasLength(1), reason: 'the answer');
      expect(searchChatDocs([q], 'молочка'), isEmpty, reason: 'an option not picked');
    });

    test('status, Confirm and Retry rows are never hits', () {
      for (final k in [AiMessageKind.status, AiMessageKind.confirm, AiMessageKind.retry]) {
        expect(chatSearchDocOf(_m('x', k, 'BIM')), isNull, reason: k);
      }
      expect(chatSearchDocOf(_m('p', AiMessageKind.photo, 'кава BIM')), isNotNull, reason: 'a caption');
    });
  });

  group('searchChatDocs', () {
    test('whole words first, newest first inside a group; empty query without dates = nothing', () {
      final docs = [
        chatSearchDocOf(_m('old-word', AiMessageKind.text, 'купив сир', at: '2026-11-01T10:00:00.000000Z'))!,
        chatSearchDocOf(_m('new-part', AiMessageKind.text, 'сирники', at: '2026-11-20T10:00:00.000000Z'))!,
        chatSearchDocOf(_m('new-word', AiMessageKind.text, 'сир і хліб', at: '2026-11-10T10:00:00.000000Z'))!,
        chatSearchDocOf(_m('none', AiMessageKind.text, 'кава'))!,
      ];
      expect(searchChatDocs(docs, 'сир').map((d) => d.id), ['new-word', 'old-word', 'new-part']);
      expect(searchChatDocs(docs, ''), isEmpty);
      expect(searchChatDocs(docs, 'сир', limit: 1).single.id, 'new-word');
    });

    test('the date filter matches the message day OR the receipt day (app time zone)', () {
      final plain = chatSearchDocOf(_m('plain', AiMessageKind.text, 'BIM', at: '2026-11-09T20:00:00.000000Z'))!;
      final other = chatSearchDocOf(_m('other', AiMessageKind.text, 'BIM', at: '2026-11-12T10:00:00.000000Z'))!;
      final draft = chatSearchDocOf(_draft)!; // sent 23 Nov, receipt of 9 Nov
      // 9 Nov in Istanbul = 8 Nov 21:00Z .. 9 Nov 21:00Z.
      final nov9 = ChatDateRange.days(DateTime.utc(2026, 11, 9, 9), DateTime.utc(2026, 11, 9, 9));
      expect(nov9.fromUtc, DateTime.utc(2026, 11, 8, 21));
      expect(nov9.toUtc, DateTime.utc(2026, 11, 9, 21));
      expect(
        searchChatDocs([plain, other, draft], '', range: nov9).map((d) => d.id),
        ['draft', 'plain'],
      );
      expect(searchChatDocs([plain, other, draft], 'bim', range: nov9), hasLength(2));
      // 20:59Z is 23:59 on the 9th in Istanbul; 21:00Z is midnight of the 10th.
      final late = chatSearchDocOf(_m('late', AiMessageKind.text, 'x', at: '2026-11-09T20:59:00.000000Z'))!;
      final next = chatSearchDocOf(_m('next', AiMessageKind.text, 'x', at: '2026-11-09T21:00:00.000000Z'))!;
      expect(searchChatDocs([late, next], '', range: nov9).map((d) => d.id), ['late']);
    });

    test('ChatDateRange JSON round-trips; an open end stays open', () {
      const r = ChatDateRange(fromUtc: null, toUtc: null);
      expect(r.isOpen, isTrue);
      final half = ChatDateRange.fromJson(ChatDateRange(fromUtc: DateTime.utc(2026, 1, 1)).toJson());
      expect(half.fromUtc, DateTime.utc(2026, 1, 1));
      expect(half.toUtc, isNull);
    });
  });

  test('mergeChatHits: device + hub copies of a message count once', () {
    final a = _m('a', AiMessageKind.text, 'BIM');
    final b = _m('b', AiMessageKind.text, 'BIM', at: '2026-11-11T10:00:00.000000Z');
    expect(mergeChatHits([a, b, a], 'bim').map((m) => m.id), ['b', 'a']);
  });

  test('chatSnippet: a window around the match on one line', () {
    final text = '${'x' * 100} знайди BIM тут\nдругий рядок ${'y' * 100}';
    final s = chatSnippet(text, 'bim', width: 40);
    expect(s, contains('BIM'));
    expect(s.startsWith('…'), isTrue);
    expect(s.endsWith('…'), isTrue);
    expect(s.contains('\n'), isFalse);
    expect(chatSnippet('short', 'nothing'), 'short');
  });
}
