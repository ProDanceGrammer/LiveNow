import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show OrderingTerm;
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/core/ids.dart';
import 'package:livenow/data/ai/llm_client.dart';
import 'package:livenow/data/ai/ocr_client.dart';
import 'package:livenow/domain/ai/ai_job_runner.dart' show kModelProcessingLimit;
import 'package:livenow/data/ai/receipt_extractors.dart';
import 'package:livenow/data/database.dart' show BudgetCategory;
import 'package:livenow/domain/ai/ai_batch_service.dart';
import 'package:livenow/domain/ai/ai_draft.dart' show DraftCard, kAddedLineBase;
import 'package:livenow/domain/ai/ai_protocol.dart';
import 'package:livenow/domain/ai/extracted_receipt.dart';
import 'package:livenow/domain/ai/job_progress.dart';
import 'package:livenow/domain/ai/receipt_extractor.dart';
import 'package:livenow/domain/budget_rules.dart' show BudgetUnit;
import 'package:livenow/domain/postpone_rules.dart';

import '../../data/ai/mock_llm_server.dart';
import 'ai_runner_support.dart';
import 'ai_test_support.dart' show Seed;

/// E1 (BIM, card 6141): five lines, 391.50 TRY.
List<ReceiptLine> e1Lines() => [
  rl('HAŞHAŞLI ÇÖREK 150 G', 48.00),
  rl('EKMEK KÖY 600G', 64.00),
  rl('SALAM HİNDİ FIST.50G', 65.00, qty: 2, unit: 'ad', unitPrice: 32.5, grams: 50),
  rl('KURU KAYISI 250 G', 162.50),
  rl('MISIR CİPSİ 200G', 52.00),
];

void main() {
  late RunnerEnv env;
  late MockLlmServer llmServer;
  late MockOcrServer ocrServer;

  setUpAll(() {
    HttpOverrides.global = null;
    initPostponeTimeZoneData();
  });
  setUp(() async {
    env = RunnerEnv();
    llmServer = await MockLlmServer.start();
    ocrServer = await MockOcrServer.start();
  });
  tearDown(() async {
    await env.close();
    await llmServer.close();
    await ocrServer.close();
  });

  LlmClient llmClient() => LlmClient(
    baseUrl: llmServer.url,
    model: 'm',
    requestTimeout: const Duration(seconds: 5),
    maxRetries: 0,
    retryBaseDelay: Duration.zero,
  );

  /// The shop action the BIM receipt falls into (19:40 local = 16:40Z).
  Future<String> bazaarAction() => env.actions.createAction(
    name: '🍓 Базар',
    startAt: DateTime.utc(2026, 10, 8, 16, 0),
    endAt: DateTime.utc(2026, 10, 8, 17, 0),
  );

  group('A. receipt', () {
    test('E1: OCR text + model JSON end to end -> draft with categories, quantities, sum ok', () async {
      await env.init(
        llm: llmClient(),
        realExtractor: OcrLlmExtractor(
          ocr: OcrClient(baseUrl: ocrServer.url),
          llm: llmClient(),
        ),
      );
      ocrServer.reply = ocrReply([
        'BIM BIRLESIK MAGAZALAR',
        'HASHASLI COREK 150 G  48,00',
        'EKMEK KOY 600G  64,00',
        'TOPLAM 112,00',
      ]);
      llmServer.enqueueJson(
        receiptOf([
          rl('HAŞHAŞLI ÇÖREK 150 G', 48.00),
          rl('EKMEK KÖY 600G', 64.00),
        ]).toJson(),
      );
      await bazaarAction();
      final jobId = await env.sendReceipt();

      expect(await env.runner.runNext(), isTrue);
      expect(await env.runner.runNext(), isFalse, reason: 'draft-first: waits for Confirm');

      final job = await env.job(jobId);
      expect(job.state, AiJobState.draftReady);
      expect(job.stage, AiStage.waiting);
      final d = await env.draft(jobId);
      final lines = d.lines;
      expect(lines.length, 2);
      expect(lines[0]['category_name'], contains('Снеки'));
      expect(lines[0]['quantity'], 48);
      expect(lines[0]['unit_price'], 1);
      expect(lines[1]['category_name'], contains('Хліб'));
      expect(lines[1]['quantity'], closeTo(0.6, 1e-9));
      expect(lines[1]['unit_price'], closeTo(106.6667, 1e-3));
      expect(d.sum['ok'], isTrue);
      expect(d.json['action']['new'], isFalse, reason: 'ties to the running Базар action');
      expect(await env.count('budget_transactions'), 0, reason: 'nothing written yet');
      // photo: stored on the hub, bytes dropped (that edit syncs to the phone)
      final blob = await env.db.select(env.db.aiBlobsTable).getSingle();
      expect(blob.storedOnHubAt, isNotNull);
      expect(blob.data, isNull);
      expect(env.stored, [blob.id]);
      // exactly one status line, showing the last stage
      final status = await env.messages(jobId, AiMessageKind.status);
      expect(status, hasLength(1));
      expect(status.single.body, AiStage.waiting);
    });

    test('draft-first: Confirm commits exactly once, counts the receipt, writes rates', () async {
      await env.init();
      final actionId = await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      final d = await env.draft(jobId);
      expect(d.lines.length, 5);
      expect(d.sum['ok'], isTrue);
      expect(d.lines[2]['quantity'], closeTo(0.1, 1e-9));
      expect(d.lines[2]['unit_price'], closeTo(650, 1e-6));
      expect(d.lines[3]['quantity'], closeTo(0.25, 1e-9));

      await env.chat.confirmDraft(d.messageId);
      expect(await env.runner.runNext(), isTrue);
      expect(await env.runner.runNext(), isFalse);

      expect((await env.job(jobId)).state, AiJobState.done);
      final txs = await env.transactions();
      expect(txs.length, 5);
      expect(txs.every((t) => t.actionId == actionId), isTrue);
      expect(txs.every((t) => t.rateCount == 36 && t.rateInteract == 44), isTrue);
      expect(
        txs.fold(0.0, (a, t) => a + t.unitPrice * t.quantity),
        closeTo(391.5, 0.02),
      );
      // the account rates are untouched (rates live on the transactions)
      final mono = await (env.db.select(env.db.budgetAccountsTable)
            ..where((t) => t.id.equals(env.monoAcc)))
          .getSingle();
      expect(mono.rateToBase, 44);
      expect(await env.count('ai_batches'), 1);
      expect(await env.settings.confirmedCount(), 1);
      final result = await env.message(jobId, AiMessageKind.result);
      expect(result!.body, contains('Записано'));
      expect(result.body, contains('391.50'));
    });

    test('crash/resume: running the commit again yields the same rows, no duplicates', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      await env.confirm(jobId);
      expect((await env.job(jobId)).state, AiJobState.done);
      final before = await env.transactions();
      final ids = {for (final t in before) t.id};
      expect(ids, {for (var i = 0; i < 5; i++) deriveId(jobId, 'tx', i)});
      final items = await env.count('ai_batch_items');

      // "Killed after half": last two transactions and their journal are gone,
      // the draft forgot it committed them, the job was left committing.
      final batch = (await env.db.select(env.db.aiBatchesTable).getSingle()).id;
      for (final i in [3, 4]) {
        await env.db.customStatement(
          'DELETE FROM budget_transactions WHERE id = ?',
          [deriveId(jobId, 'tx', i)],
        );
        await env.db.customStatement(
          'DELETE FROM ai_batch_items WHERE batch_id = ? AND position = ?',
          [batch, 10 + i * 10 + 9],
        );
      }
      final m = (await env.message(jobId, AiMessageKind.draft))!;
      final json = jsonDecode(m.contentJson) as Map<String, dynamic>;
      for (final l in json['lines'] as List) {
        final line = l as Map<String, dynamic>;
        if (line['i'] == 3 || line['i'] == 4) line['committed'] = false;
      }
      await env.db.customStatement(
        'UPDATE ai_messages SET content_json = ? WHERE id = ?',
        [jsonEncode(json), m.id],
      );
      await env.db.customStatement(
        "UPDATE ai_jobs SET state = 'committing', attempts = 0 WHERE id = ?",
        [jobId],
      );

      expect(await env.runner.runNext(), isTrue);
      final after = await env.transactions();
      expect({for (final t in after) t.id}, ids);
      expect(after.length, 5);
      expect(await env.count('ai_batches'), 1);
      expect(await env.count('ai_batch_items'), items);
      expect((await env.job(jobId)).state, AiJobState.done);
      expect((await env.job(jobId)).attempts, 1);
      // and once more, fully done: nothing to do, nothing changes
      expect(await env.runner.runNext(), isFalse);
      expect(await env.count('budget_transactions'), 5);
    });

    test('progress: resume and saving write v2 rows with remaining_ms; totals are learned', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      // A probe table records every status row the hub writes (the row itself
      // is overwritten in place, only its last state would survive).
      await env.db.customStatement('CREATE TABLE probe(c TEXT)');
      for (final ev in ['INSERT', 'UPDATE']) {
        await env.db.customStatement(
          "CREATE TRIGGER probe_$ev AFTER $ev ON ai_messages WHEN NEW.kind = 'status' "
          'BEGIN INSERT INTO probe VALUES (NEW.content_json); END',
        );
      }
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      await env.confirm(jobId);
      expect((await env.job(jobId)).state, AiJobState.done);
      final rows = [
        for (final r in await env.db.customSelect('SELECT c FROM probe').get())
          jsonDecode(r.read<String>('c')) as Map<String, dynamic>,
      ];
      Map<String, dynamic> step(String key) =>
          rows.lastWhere((r) => r['step'] == key, orElse: () => const {});
      for (final key in [JobSteps.apply, JobSteps.saving]) {
        final r = step(key);
        expect(r['v'], 2, reason: key);
        expect(r['remaining_ms'], isA<int>(), reason: key);
        expect(r['remaining_ms'], greaterThan(0), reason: key);
        expect(r['step_index'], isA<int>(), reason: key);
        expect(r['step_count'], greaterThanOrEqualTo(r['step_index'] as int), reason: key);
      }
      // The first step of the first run already knows the whole plan's time.
      final first = rows.firstWhere((r) => r['step'] == JobSteps.ocr);
      expect(first['remaining_ms'], greaterThan(first['estimate_ms'] as int));
      final totals = JobTotals.decode(await env.settings.get(AiSettingKey.jobTotals));
      expect(totals.expectedMs(JobTotals.keyFor(AiJobKind.receipt, 0)) ?? totals.expectedMs(JobTotals.keyFor(AiJobKind.receipt, 1)), isNotNull);
      expect(totals.expectedMs(JobTotals.keyFor(AiJobKind.receipt, 0, resume: true)), isNotNull);
    });

    test('crash/resume: a running job restarts without a second extraction', () async {
      await env.init();
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      expect(env.extractor.calls, 1);
      await env.db.customStatement(
        "UPDATE ai_jobs SET state = 'running' WHERE id = ?",
        [jobId],
      );
      expect(await env.runner.runNext(), isTrue);
      expect(env.extractor.calls, 1, reason: 'the stored draft carries what was read');
      expect((await env.job(jobId)).state, AiJobState.draftReady);
      expect(await env.count('ai_messages', "kind = 'draft'"), 1);
      expect(await env.count('ai_messages', "kind = 'status'"), 1);
    });

    test('U7: an unknown weight asks; the answer is learned and completes the job', () async {
      await env.init();
      await bazaarAction();
      final jobId = await env.sendReceipt(
        receiptOf([rl('KURU KAYISI 250 G', 162.50), rl('SAKA SU', 20.00)]),
      );
      await env.drain();
      var job = await env.job(jobId);
      expect(job.state, AiJobState.needsInput);
      final q = (await env.message(jobId, AiMessageKind.question))!;
      final card = QuestionCard.fromJson(jsonDecode(q.contentJson) as Map<String, dynamic>);
      expect(card.questions.single.id, 'weight:1');
      expect(card.questions.single.options, contains('1 кг'));
      var d = await env.draft(jobId);
      expect(d.lines[1]['needs_answer'], isTrue);
      expect(d.lines[1]['quantity'], isNull);

      await env.chat.answerQuestion(q.id, 'weight:1', '1 кг');
      await env.drain();
      job = await env.job(jobId);
      expect(job.state, AiJobState.draftReady);
      d = await env.draft(jobId);
      expect(d.lines[1]['needs_answer'], isFalse);
      expect(d.lines[1]['quantity'], closeTo(1.0, 1e-9));
      final alias = await env.aliases.row('SAKA SU');
      expect(alias!.weightGramsDefault, 1000);

      await env.chat.confirmDraft(d.messageId);
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.done);
      expect((await env.transactions()).length, 2);
    });

    test('Q1: a receipt is never written unseen; Confirm waits for the open questions', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      final jobId = await env.sendReceipt(
        receiptOf([rl('KURU KAYISI 250 G', 162.50), rl('SAKA SU', 20.00)]),
      );
      await env.drain();
      var job = await env.job(jobId);
      expect(job.state, AiJobState.needsInput);
      expect(await env.count('budget_transactions'), 0, reason: 'nothing before Confirm');
      expect(await env.count('ai_batches'), 0);

      final q = (await env.message(jobId, AiMessageKind.question))!;
      await env.chat.answerQuestion(q.id, 'weight:1', '1 кг');
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.draftReady);
      expect(await env.count('budget_transactions'), 0);

      await env.confirm(jobId);
      job = await env.job(jobId);
      expect(job.state, AiJobState.done);
      expect((await env.transactions()).length, 2);
      expect(await env.count('ai_batch_items'), 2, reason: 'one transaction per line');
    });

    test('I2: a sum mismatch commits nothing and says by how much', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      final r = receiptOf(e1Lines(), total: 400.00);
      final jobId = await env.sendReceipt(r);
      await env.drain();
      final job = await env.job(jobId);
      expect(job.state, AiJobState.draftReady);
      expect(await env.count('budget_transactions'), 0);
      final err = (await env.message(jobId, AiMessageKind.error))!;
      expect(err.body, contains('391.50'));
      expect(err.body, contains('400.00'));
      expect(err.body, contains('-8.50'));
      // Confirm does not force it through.
      final d = await env.draft(jobId);
      await env.chat.confirmDraft(d.messageId);
      await env.drain();
      expect(await env.count('budget_transactions'), 0);
      expect((await env.job(jobId)).state, AiJobState.draftReady);
    });

    test('I6: a receipt that was already recorded shows what was saved and asks', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      final first = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      await env.confirm(first);
      expect((await env.job(first)).state, AiJobState.done);
      // Another photo of the same paper (own hash): found by shop + minute + total.
      final second = await env.sendReceipt();
      await env.drain();
      final job = await env.job(second);
      expect(job.state, AiJobState.needsInput);
      expect(await env.count('budget_transactions'), 5);
      final q = (await env.message(second, AiMessageKind.question))!;
      final card = QuestionCard.fromJson(jsonDecode(q.contentJson) as Map<String, dynamic>);
      expect(card.questions.single.id, 'seen');
      final seen = Map<String, dynamic>.from((await env.draft(second)).json['seen'] as Map);
      expect((seen['lines'] as List), hasLength(5));

      // "Leave as it is": done, still nothing new.
      await env.chat.answerQuestion(q.id, 'seen', 'Залишити як є', optionId: 'seen:leave');
      await env.drain();
      expect((await env.job(second)).state, AiJobState.done);
      expect(await env.count('budget_transactions'), 5);
    });

    test('I6: the same photo is recognised even when the reading differs', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      final first = await env.sendReceipt(receiptOf(e1Lines()), true);
      await env.drain();
      await env.confirm(first);
      // Same file, but the OCR read another total and no time this time.
      final second = await env.sendReceipt(receiptOf(e1Lines(), at: '2026-10-09T10:00:00'), true);
      await env.drain();
      final q = (await env.message(second, AiMessageKind.question))!;
      expect(QuestionCard.fromJson(jsonDecode(q.contentJson) as Map<String, dynamic>).questions.single.id, 'seen');
    });

    test('I6: "process again" adds a new copy on purpose', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      final first = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      await env.confirm(first);
      final second = await env.sendReceipt();
      await env.drain();
      final q = (await env.message(second, AiMessageKind.question))!;
      await env.chat.answerQuestion(q.id, 'seen', 'Обробити ще раз', optionId: 'seen:again');
      await env.drain();
      await env.confirm(second);
      expect((await env.job(second)).state, AiJobState.done);
      expect(await env.count('budget_transactions'), 10);
    });

    test('I6: "edit saved" takes the old rows back and saves the corrected receipt in place', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      final first = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      await env.confirm(first);
      final second = await env.sendReceipt();
      await env.drain();
      final q = (await env.message(second, AiMessageKind.question))!;
      await env.chat.answerQuestion(q.id, 'seen', 'Змінити збережене', optionId: 'seen:edit');
      await env.drain();
      expect(await env.count('budget_transactions'), 0, reason: 'taken back until the new Confirm');
      await env.confirm(second);
      expect((await env.job(second)).state, AiJobState.done);
      expect(await env.count('budget_transactions'), 5);
    });

    test('I6: an undone receipt is not "seen" any more', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      final first = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      await env.confirm(first);
      final batches = await env.db.select(env.db.aiBatchesTable).get();
      await AiBatchService(env.db).undoBatch(batches.single.id);
      final second = await env.sendReceipt();
      await env.drain();
      expect(await env.message(second, AiMessageKind.question), isNull);
      expect((await env.draft(second)).json['seen'], isNull);
    });

    test('E2: a split tender records only the user lines', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      await env.aliases.remember('PEYNIR 400G', categoryId: env.bread);
      await env.aliases.remember('ZEYTIN 500G', categoryId: env.salami);
      final jobId = await env.sendReceipt(
        receiptOf(
          [
            rl('PEYNIR 400G', 99.95),
            rl('ZEYTIN 500G', 95.50),
            rl('SAKIZ A', 25.00),
            rl('SAKIZ B', 25.00),
            rl('MAKARNA 500G', 99.00),
          ],
          total: 344.45,
          tenders: const [
            Tender(method: 'card', last4: '1111', amount: 149.00),
            Tender(method: 'card', last4: '6141', amount: 195.45),
          ],
        ),
      );
      await env.drain();
      await env.confirm(jobId);
      expect((await env.job(jobId)).state, AiJobState.done);
      final d = await env.draft(jobId);
      expect([for (final l in d.lines) l['i']], [0, 1]);
      expect(d.sum['expected'], 195.45);
      final txs = await env.transactions();
      expect(txs.length, 2);
      expect(
        txs.fold(0.0, (a, t) => a + t.unitPrice * t.quantity),
        closeTo(195.45, 0.02),
      );
    });

    // Bug 2026-11-10: two payments without card digits; answering "which one is
    // yours" asked the same question again forever (its amount's first 4
    // digits were taken as a card number).
    for (final typed in [false, true]) {
      test('E2: the "which payment" answer is taken (${typed ? 'option text, no id' : 'tapped option'})', () async {
        await env.init(autoMode: true);
        await bazaarAction();
        await env.aliases.remember('PEYNIR 400G', categoryId: env.bread);
        await env.aliases.remember('ZEYTIN 500G', categoryId: env.salami);
        final jobId = await env.sendReceipt(
          receiptOf(
            [
              rl('PEYNIR 400G', 99.95),
              rl('ZEYTIN 500G', 95.50),
              rl('SAKIZ A', 25.00),
              rl('SAKIZ B', 25.00),
              rl('MAKARNA 500G', 99.00),
            ],
            total: 344.45,
            tenders: const [
              Tender(method: 'card', amount: 149.00),
              Tender(method: 'card', amount: 195.45),
            ],
          ),
        );
        await env.drain();
        expect((await env.job(jobId)).state, AiJobState.needsInput);
        final q = (await env.message(jobId, AiMessageKind.question))!;
        final asked = QuestionCard.fromJson(jsonDecode(q.contentJson) as Map<String, dynamic>)
            .questions
            .singleWhere((x) => x.id == 'mine');
        expect(asked.optionIds, ['tender:0', 'tender:1']);
        await env.chat.answerQuestion(
          q.id,
          'mine',
          asked.options[1],
          optionId: typed ? null : asked.optionIds[1],
        );
        await env.drain();
        final again = await env.message(jobId, AiMessageKind.question);
        final ids = again == null
            ? const <String>[]
            : [
                for (final x in QuestionCard.fromJson(jsonDecode(again.contentJson) as Map<String, dynamic>).questions)
                  x.id,
              ];
        expect(ids, isNot(contains('mine')));
        final d = await env.draft(jobId);
        expect([for (final l in d.lines) l['i']], [0, 1]);
        expect(d.sum['expected'], 195.45);
      });
    }

    test('E2: a "which payment" answer that names no payment says so on the next card', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      final jobId = await env.sendReceipt(
        receiptOf(
          [rl('PEYNIR 400G', 99.95), rl('SAKIZ A', 25.00)],
          total: 124.95,
          tenders: const [
            Tender(method: 'card', amount: 25.00),
            Tender(method: 'card', amount: 99.95),
          ],
        ),
      );
      await env.drain();
      final q = (await env.message(jobId, AiMessageKind.question))!;
      await env.chat.answerQuestion(q.id, 'mine', '2048');
      await env.drain();
      final next = (await env.message(jobId, AiMessageKind.question))!;
      final mine = QuestionCard.fromJson(jsonDecode(next.contentJson) as Map<String, dynamic>)
          .questions
          .singleWhere((x) => x.id == 'mine');
      expect(mine.text, contains('Не знайшов оплату «2048»'));
    });

    test('E3: a changed price creates the wrapper; the batch undoes it as a whole', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      final seed = await env.budget.settings();
      expect(seed.baseCurrency, 'EUR');
      final apple = await env.budget.saveCategory(
        CategoryInputLike.leaf('Яблука Granny Smith', 159.95, env.groupFood, env.tryAcc, env.monoAcc),
      );
      await env.aliases.remember('ELMA GRANNY SMITH', categoryId: apple);
      final jobId = await env.sendReceipt(
        receiptOf([
          rl('ELMA GRANNY SMITH', 113.44, qty: 1.135, unit: 'kg', unitPrice: 99.95),
        ]),
      );
      await env.drain();
      await env.confirm(jobId);
      expect((await env.job(jobId)).state, AiJobState.done);
      final d = await env.draft(jobId);
      expect(d.lines.single['price_change'], isTrue);
      expect(d.lines.single['new_category'], isTrue);

      final cats = await (env.db.select(env.db.budgetCategoriesTable)
            ..where((t) => t.name.equals('Яблука Granny Smith')))
          .get();
      expect(cats.length, 3, reason: 'wrapper + old leaf + new leaf');
      final wrapper = cats.firstWhere((c) => c.price == null);
      final old = cats.firstWhere((c) => c.id == apple);
      expect(old.parentId, wrapper.id);
      expect(wrapper.parentId, env.groupFood);
      final tx = (await env.transactions()).single;
      expect(tx.quantity, closeTo(1.135, 1e-9));
      final newLeaf = cats.firstWhere((c) => c.parentId == wrapper.id && c.id != apple);
      expect(tx.categoryId, newLeaf.id);
      expect(newLeaf.price, closeTo(99.947, 1e-3));

      final batchId = (await env.db.select(env.db.aiBatchesTable).getSingle()).id;
      final undo = await AiBatchService(env.db).undoBatch(batchId);
      expect(undo.skipped, isEmpty);
      expect(await env.count('budget_transactions'), 0);
      final left = await (env.db.select(env.db.budgetCategoriesTable)
            ..where((t) => t.name.equals('Яблука Granny Smith')))
          .get();
      expect(left.single.id, apple);
      expect(left.single.parentId, env.groupFood);
    });

    test('a Confirm with edits applies them to the lines before the commit', () async {
      await env.init();
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      final d = await env.draft(jobId);
      await env.chat.confirmDraft(d.messageId, edits: const [LineEdit(index: 2, quantity: 0.2)]);
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.done);
      final salami = (await env.transactions()).where((t) => t.categoryId != null).firstWhere(
        (t) => (t.quantity - 0.2).abs() < 1e-9,
      );
      expect(salami.unitPrice, closeTo(325, 1e-6), reason: 'amount kept, price follows the quantity');
    });

    test('a Confirm that sets quantity AND price keeps the printed amount; the unit edit is applied', () async {
      await env.init();
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      final d = await env.draft(jobId);
      // 0.2 kg x 325 is the printed 65 of line 2 (the list sends both numbers).
      await env.chat.confirmDraft(
        d.messageId,
        edits: const [LineEdit(index: 2, quantity: 0.2, unitPrice: 325, unit: 'kilogram')],
      );
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.done);
      final line = (await env.draft(jobId)).lines.firstWhere((l) => l['i'] == 2);
      expect(line['quantity'], closeTo(0.2, 1e-9));
      expect(line['unit_price'], closeTo(325, 1e-9));
      expect(line['unit'], 'kilogram');
      final sum = (await env.draft(jobId)).sum;
      expect(sum['ok'], isTrue, reason: 'the printed amounts are untouched');
    });

    test('a Confirm can create a new category in a group, typed by the user', () async {
      await env.init();
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf([rl('SAKA SU', 20.00)]));
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.needsInput);
      final d = await env.draft(jobId);
      await env.chat.confirmDraft(
        d.messageId,
        edits: [
          LineEdit(
            index: 0,
            categoryId: env.groupFood,
            newName: 'Вода Saka',
            quantity: 1,
            unitPrice: 20,
            unit: 'piece',
          ),
        ],
      );
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.done);
      final tx = (await env.transactions()).single;
      expect(tx.unitPrice * tx.quantity, closeTo(20, 1e-6));
      final cat = await (env.db.select(env.db.budgetCategoriesTable)
            ..where((t) => t.id.equals(tx.categoryId!)))
          .getSingle();
      expect(cat.name, contains('Вода Saka'));
      expect(cat.parentId, env.groupFood);
    });

    test('a category created in the list is the default of the next receipt', () async {
      await env.init();
      await bazaarAction();
      final first = await env.sendReceipt(receiptOf([rl('ZZQX KALEM', 20.00, grams: 100)]));
      await env.drain();
      final d = await env.draft(first);
      await env.chat.confirmDraft(
        d.messageId,
        edits: [
          LineEdit(index: 0, categoryId: env.groupFood, newName: 'Вода Saka', quantity: 1, unitPrice: 20, unit: 'piece'),
        ],
      );
      await env.drain();
      final made = (await env.transactions()).single.categoryId;

      final second = await env.sendReceipt(receiptOf([rl('ZZQX KALEM', 20.00, grams: 100)], at: '2026-10-09T11:00:00'));
      await env.drain();
      final line = (await env.draft(second)).lines.single;
      expect(line['needs_answer'], isFalse, reason: 'known product: no question');
      expect(line['category_id'], made);
      expect(await env.message(second, AiMessageKind.question), isNull);
    });

    test('a category picked in the list is learned for the next receipt', () async {
      await env.init();
      await bazaarAction();
      final first = await env.sendReceipt(receiptOf([rl('ZZQX KALEM', 20.00, grams: 100)]));
      await env.drain();
      await env.chat.confirmDraft(
        (await env.draft(first)).messageId,
        edits: [LineEdit(index: 0, categoryId: env.bread, quantity: 1, unitPrice: 20, unit: 'piece')],
      );
      await env.drain();
      expect((await env.job(first)).state, AiJobState.done);

      final second = await env.sendReceipt(receiptOf([rl('ZZQX KALEM', 20.00, grams: 100)], at: '2026-10-09T11:00:00'));
      await env.drain();
      final line = (await env.draft(second)).lines.single;
      expect(line['needs_answer'], isFalse);
      expect(line['category_id'], isNotNull);
    });

    test('the same product twice on one receipt is asked ONCE, and one answer fits both', () async {
      await env.init();
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf([rl('ZZQX KALEM', 20.00, grams: 100), rl('ZZQX KALEM', 20.00, grams: 100)]));
      await env.drain();
      final q = (await env.message(jobId, AiMessageKind.question))!;
      final ids = [
        for (final x in QuestionCard.fromJson(jsonDecode(q.contentJson) as Map<String, dynamic>).questions) x.id,
      ];
      expect(ids, ['cat:0'], reason: 'one question for both lines');
      final d = await env.draft(jobId);
      expect(d.lines.map((l) => l['needs_answer']), [true, true]);

      // The answer to the first line (by text) decides the second one too.
      final asked = QuestionCard.fromJson(jsonDecode(q.contentJson) as Map<String, dynamic>).questions.single;
      // Nothing similar exists: the one offer is "create it in the group".
      await env.chat.answerQuestion(q.id, 'cat:0', asked.options.last, optionId: asked.optionIds.last);
      await env.drain();
      final after = await env.draft(jobId);
      expect(after.lines.map((l) => l['needs_answer']), [false, false]);
      expect(after.lines[0]['category_id'], after.lines[1]['category_id']);
    });

    test('two lines that create the same new category create it once', () async {
      await env.init();
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf([rl('ZZQX KALEM', 20.00, grams: 100), rl('ZZQX KALEM', 20.00, grams: 100)]));
      await env.drain();
      LineEdit pick(int i) => LineEdit(
        index: i,
        categoryId: env.groupFood,
        newName: 'Вода Saka',
        quantity: 1,
        unitPrice: 20,
        unit: 'piece',
      );
      await env.chat.confirmDraft((await env.draft(jobId)).messageId, edits: [pick(0), pick(1)]);
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.done);
      final txs = await env.transactions();
      expect(txs, hasLength(2));
      expect(txs[0].categoryId, txs[1].categoryId);
      final made = [
        for (final c in await env.db.select(env.db.budgetCategoriesTable).get())
          if (c.name.contains('Вода Saka')) c,
      ];
      expect(made, hasLength(1));
    });

    test('LineEdit JSON: unit and new_name round-trip, an old payload still parses', () async {
      await env.init(); // the group's tearDown closes the env
      const e = LineEdit(index: 3, categoryId: 'g', newName: 'X', quantity: 2, unitPrice: 5, unit: 'piece');
      final back = LineEdit.fromJson(e.toJson());
      expect([back.index, back.categoryId, back.newName, back.quantity, back.unitPrice, back.unit], [3, 'g', 'X', 2.0, 5.0, 'piece']);
      final old = LineEdit.fromJson({'i': 1, 'category_id': 'c', 'quantity': 1, 'unit_price': 2});
      expect(old.unit, isNull);
      expect(old.newName, isNull);
    });

    test('a misread delete drops the extra line, keeps the printed total, commits the rest', () async {
      await env.init();
      await bazaarAction();
      // OCR invented a 6th line: the lines overshoot the printed 391.50.
      final jobId = await env.sendReceipt(
        receiptOf([...e1Lines(), rl('MISIR CİPSİ 200G', 10.00)], total: 391.50),
      );
      await env.drain();
      var d = await env.draft(jobId);
      expect(d.sum['ok'], isFalse);
      await env.chat.confirmDraft(d.messageId, edits: const [LineEdit(index: 5, misread: true)]);
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.done);
      d = await env.draft(jobId);
      expect(d.sum['ok'], isTrue);
      expect(d.sum['expected'], closeTo(391.5, 1e-9), reason: 'printed total unchanged');
      expect(d.lines[5]['skipped'], isTrue);
      expect(d.lines.where((l) => l['committed'] == true).length, 5);
      expect((await env.transactions()).length, 5);
    });

    test('Confirm on a short receipt writes nothing, says so in a NEW message and '
        'reopens the card; accepting the mismatch saves the lines as they are', () async {
      await env.init();
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf(e1Lines().take(4).toList(), total: 391.50));
      await env.drain();
      var d = await env.draft(jobId);
      expect(d.sum['ok'], isFalse);

      // A plain Confirm (an older app): blocked, but visibly.
      final firstConfirm = await env.chat.confirmDraft(d.messageId);
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.draftReady);
      expect(await env.transactions(), isEmpty);
      final blocked = [
        for (final m in await env.messages(jobId, AiMessageKind.error))
          if (m.body.startsWith('Не записано')) m,
      ];
      expect(blocked, hasLength(1));
      d = await env.draft(jobId);
      var card = DraftCard.fromJson(d.json);
      expect(card.confirmBlocked(firstConfirm), isTrue, reason: 'the card offers Confirm again');
      expect(card.userConfirmed, isFalse);

      // Confirm again, accepting the mismatch: the 4 lines are written.
      final second = await env.chat.confirmDraft(d.messageId, acceptMismatch: true);
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.done);
      expect((await env.transactions()).length, 4);
      card = DraftCard.fromJson((await env.draft(jobId)).json);
      expect(card.mismatchAccepted, isTrue);
      expect(card.confirmBlocked(second), isFalse);
      final notes = [
        for (final m in await env.messages(jobId, AiMessageKind.text)) m.body,
      ];
      expect(notes.any((b) => b.startsWith('Записую з розбіжністю')), isTrue);
      // Only the first Confirm produced a "not written" message.
      expect(
        [for (final m in await env.messages(jobId, AiMessageKind.error)) if (m.body.startsWith('Не записано')) m],
        hasLength(1),
      );
    });

    test('a new category at the place the user picked: the top level, or inside a new '
        'parent made at Confirm under an existing group; Undo removes them all', () async {
      await env.init();
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf(e1Lines(), total: 391.50));
      await env.drain();
      final d = await env.draft(jobId);
      await env.chat.confirmDraft(
        d.messageId,
        edits: [
          const LineEdit(index: 0, newName: 'Нова верхня', newPlace: NewCategoryPlace()),
          LineEdit(
            index: 1,
            newName: 'Кетчуп',
            newPlace: NewCategoryPlace(anchorId: env.groupFood, newParents: const ['Соуси']),
          ),
        ],
      );
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.done);
      final cats = await env.db.select(env.db.budgetCategoriesTable).get();
      final top = cats.singleWhere((c) => c.name.contains('Нова верхня'));
      expect(top.parentId, isNull, reason: 'no parent');
      // A new parent gets an icon from its name too.
      final sauces = cats.singleWhere((c) => c.name == '🥫 Соуси');
      expect(sauces.parentId, env.groupFood, reason: 'the new parent went where it was put');
      final ketchup = cats.singleWhere((c) => c.name.contains('Кетчуп'));
      expect(ketchup.parentId, sauces.id);
      final txs = await env.transactions();
      expect(txs.where((t) => t.categoryId == top.id), hasLength(1));
      expect(txs.where((t) => t.categoryId == ketchup.id), hasLength(1));

      final batchId = (await env.db.select(env.db.aiBatchesTable).getSingle()).id;
      final undo = await AiBatchService(env.db).undoBatch(batchId);
      expect(undo.skipped, isEmpty);
      final left = await env.db.select(env.db.budgetCategoriesTable).get();
      for (final name in ['Нова верхня', 'Соуси', 'Кетчуп']) {
        expect(left.where((c) => c.name.contains(name)), isEmpty, reason: name);
      }
    });

    test('NewCategoryPlace / place answer ids round-trip; junk is refused', () async {
      await env.init();
      const p = NewCategoryPlace(anchorId: 'g', newParents: ['A', 'B']);
      expect(NewCategoryPlace.fromJson(p.toJson()), p);
      expect(NewCategoryPlace.fromJson(const NewCategoryPlace().toJson())!.isTopLevel, isTrue);
      expect(p.withNewParent('C').newParents, ['A', 'B', 'C']);
      final back = parsePlaceAnswerId(placeAnswerId('Кетчуп «Heinz»', p))!;
      expect(back.name, 'Кетчуп «Heinz»');
      expect(back.place, p);
      expect(parsePlaceAnswerId('create:g'), isNull);
      expect(parsePlaceAnswerId('place:{oops'), isNull);
      expect(parsePlaceAnswerId('place:{"name":""}'), isNull);
      final e = LineEdit.fromJson(const LineEdit(index: 2, newName: 'X', newPlace: p).toJson());
      expect(e.newPlace, p);
      final a = AddedLine.listFromJson([
        const AddedLine(name: 'n', amount: 1, newName: 'X', newPlace: NewCategoryPlace()).toJson(),
      ]).single;
      expect(a.newPlace!.isTopLevel, isTrue);
    });

    test('ConfirmDecision JSON: accept_mismatch round-trips and is absent by default', () async {
      await env.init();
      const plain = ConfirmDecision(draftMessageId: 'd', confirm: true);
      expect(plain.toJson().containsKey('accept_mismatch'), isFalse);
      expect(ConfirmDecision.fromJson(plain.toJson()).acceptMismatch, isFalse);
      const yes = ConfirmDecision(draftMessageId: 'd', confirm: true, acceptMismatch: true);
      expect(ConfirmDecision.fromJson(yes.toJson()).acceptMismatch, isTrue);
    });

    test('an added line closes a missing-amount gap, gets a derived tx id, a re-run adds no duplicate', () async {
      await env.init();
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf(e1Lines().take(4).toList(), total: 391.50));
      await env.drain();
      var d = await env.draft(jobId);
      expect(d.sum['ok'], isFalse);
      await env.chat.confirmDraft(
        d.messageId,
        added: [AddedLine(name: 'MISIR CİPSİ 200G', amount: 52, categoryId: env.snacks)],
      );
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.done);
      d = await env.draft(jobId);
      expect(d.sum['ok'], isTrue);
      final txs = await env.transactions();
      expect(txs.length, 5);
      expect(txs.map((t) => t.id), contains(deriveId(jobId, 'tx', kAddedLineBase)));
      await env.drain();
      expect((await env.transactions()).length, 5);
    });

    test('AddedLine / misread JSON: shapes, caps and malformed entries', () async {
      await env.init();
      expect(const LineEdit(index: 1).toJson().containsKey('misread'), isFalse);
      expect(const LineEdit(index: 1, misread: true).toJson()['misread'], isTrue);
      expect(LineEdit.fromJson(const LineEdit(index: 1, misread: true).toJson()).misread, isTrue);
      expect(const ConfirmDecision(draftMessageId: 'd', confirm: true).toJson().containsKey('added'), isFalse);
      final dec = ConfirmDecision(
        draftMessageId: 'd',
        confirm: true,
        added: [const AddedLine(name: 'X', amount: 5.5, categoryId: 'c', newName: 'N')],
      );
      final back = ConfirmDecision.fromJson(dec.toJson());
      expect(back.added.single.name, 'X');
      expect(back.added.single.amount, 5.5);
      expect(back.added.single.categoryId, 'c');
      expect(back.added.single.newName, 'N');
      final tolerant = AddedLine.listFromJson([
        {'name': '  ok  ', 'amount': 1},
        {'name': '', 'amount': 1},
        {'name': 'neg', 'amount': -1},
        {'name': 'nan', 'amount': double.nan},
        {'name': 'str', 'amount': '3'},
        {'name': 'x' * 201, 'amount': 1},
        'junk',
      ]);
      expect(tolerant.map((a) => a.name), ['ok']);
      expect(AddedLine.listFromJson([for (var i = 0; i < 80; i++) {'name': 'n$i', 'amount': 1}]).length, 50);
    });

    test('Reject writes nothing and finishes the job', () async {
      await env.init();
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      final d = await env.draft(jobId);
      await env.chat.rejectDraft(d.messageId);
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.done);
      expect(await env.count('budget_transactions'), 0);
      expect(await env.count('ai_batches'), 0);
      expect(await env.settings.confirmedCount(), 0);
    });

    test('an unknown card asks once and remembers the account as a rule', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      final r = receiptOf(
        [rl('KURU KAYISI 250 G', 162.50)],
        tenders: const [Tender(method: 'card', last4: '9999', amount: 162.50)],
      );
      final jobId = await env.sendReceipt(r);
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.needsInput);
      expect(await env.count('budget_transactions'), 0);
      final q = (await env.message(jobId, AiMessageKind.question))!;
      final card = QuestionCard.fromJson(jsonDecode(q.contentJson) as Map<String, dynamic>);
      expect(card.questions.single.id, 'card:9999');
      await env.chat.answerQuestion(q.id, 'card:9999', 'Monobank');
      await env.drain();
      await env.confirm(jobId);
      expect((await env.job(jobId)).state, AiJobState.done);
      expect((await env.rules.get('card.9999'))!['account_id'], env.monoAcc);
      expect(await env.count('budget_transactions'), 1);
    });

    test('model: picks among ambiguous candidates; a failing model becomes a question', () async {
      await env.init(autoMode: true, llm: llmClient());
      await bazaarAction();
      final gouda = await env.budget.saveCategory(
        CategoryInputLike.leaf('Сир Гауда', 500, env.groupFood, env.tryAcc, env.monoAcc),
      );
      await env.budget.saveCategory(
        CategoryInputLike.leaf('Сир Едам', 450, env.groupFood, env.tryAcc, env.monoAcc),
      );

      // 1. the name is already Ukrainian (no translation call); the model chooses
      // c1 with confidence
      llmServer.enqueueJson({
        'items': [
          {'n': 1, 'pick': 'c1', 'group': 'none', 'name': '', 'confidence': 0.9},
        ],
      });
      final a = await env.sendReceipt(receiptOf([rl('Сир 200 г', 100.00, name: 'Сир 200 г')], at: '2026-10-08T19:40:00'));
      await env.drain();
      await env.confirm(a);
      expect((await env.job(a)).state, AiJobState.done);
      var d = await env.draft(a);
      expect(d.lines.single['category_id'], isNotNull);
      final tx = (await env.transactions()).single;
      expect(tx.categoryId, gouda);

      // 2. the model server has nothing to say (500): deterministic fallback.
      // 140 for 300 g is 467/kg: neither cheese has that price (500 would just be Гауда).
      final b = await env.sendReceipt(
        receiptOf([rl('Сир 300 г', 140.00, name: 'Сир 300 г')], at: '2026-10-09T10:00:00'),
      );
      await env.drain();
      expect((await env.job(b)).state, AiJobState.needsInput);
      d = await env.draft(b);
      expect(d.lines.single['needs_answer'], isTrue);
      final q = (await env.message(b, AiMessageKind.question))!;
      final card = QuestionCard.fromJson(jsonDecode(q.contentJson) as Map<String, dynamic>);
      expect(card.questions.single.id, 'cat:0');
      // Options carry their group, so same-named categories can be told apart.
      expect(
        card.questions.single.options,
        containsAll(['Їжа › Сир Гауда', 'Їжа › Сир Едам']),
      );
      expect(await env.count('budget_transactions'), 1, reason: 'nothing guessed');

      // The user picks one; it becomes an alias and the job completes.
      await env.chat.answerQuestion(q.id, 'cat:0', 'Сир Едам');
      await env.drain();
      await env.confirm(b);
      expect((await env.job(b)).state, AiJobState.done);
      expect(await env.count('budget_transactions'), 2);
      expect((await env.aliases.row('Сир 300 г'))!.categoryId, isNotNull);
    });

    test('a tapped option is answered by its id, whatever its text says', () async {
      await env.init(autoMode: true, llm: llmClient());
      await bazaarAction();
      await env.budget.saveCategory(
        CategoryInputLike.leaf('Сир Гауда', 500, env.groupFood, env.tryAcc, env.monoAcc),
      );
      final edam = await env.budget.saveCategory(
        CategoryInputLike.leaf('Сир Едам', 450, env.groupFood, env.tryAcc, env.monoAcc),
      );
      final b = await env.sendReceipt(
        receiptOf([rl('Сир 300 г', 140.00, name: 'Сир 300 г')], at: '2026-10-09T10:00:00'),
      );
      await env.drain();
      final q = (await env.message(b, AiMessageKind.question))!;
      final question =
          QuestionCard.fromJson(jsonDecode(q.contentJson) as Map<String, dynamic>).questions.single;
      expect(question.optionIds.length, question.options.length);
      expect(question.optionIds, contains(edam));

      // The text matches no category at all: only the id says which one was tapped.
      await env.chat.answerQuestion(q.id, 'cat:0', 'щось зовсім інше', optionId: edam);
      await env.drain();
      await env.confirm(b);
      expect((await env.job(b)).state, AiJobState.done);
      // 467/kg is not Edam's 450: the commit records a price-change variant of Edam.
      final tx = (await env.transactions()).single;
      expect(
        await env.count(
          'budget_categories',
          "id = '${tx.categoryId}' AND name LIKE '%Едам%'",
        ),
        1,
        reason: 'the tapped option, not Gouda',
      );
    });

    test('a chat deleted before its job runs leaves nothing behind', () async {
      await env.init();
      await env.sendReceipt(receiptOf(e1Lines()));
      await env.chat.deleteThread(env.thread);
      await env.drain();
      expect(await env.count('ai_jobs'), 0);
      expect(await env.count('ai_threads'), 0);
      expect(await env.count('ai_messages'), 0);
      expect(env.extractor.calls, 0, reason: 'no job, no work');
    });

    test('a chat deleted while its job runs is not brought back by the job', () async {
      await env.init();
      env.extractor.onExtract = () => env.chat.deleteThread(env.thread);
      await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      expect(env.extractor.calls, greaterThanOrEqualTo(1));
      expect(await env.count('ai_threads'), 0);
      expect(await env.count('ai_jobs'), 0);
      expect(await env.count('ai_messages'), 0, reason: 'no draft, status or error for a deleted chat');
      expect(await env.count('budget_transactions'), 0);
    });

    test('a job fails after 3 attempts with an error row', () async {
      await env.init();
      env.extractor.error = const ReceiptExtractionException('OCR found no text');
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      expect(await env.runner.runNext(), isTrue);
      expect((await env.job(jobId)).state, AiJobState.queued);
      expect((await env.job(jobId)).attempts, 1);
      expect(await env.runner.runNext(), isTrue);
      expect(await env.runner.runNext(), isTrue);
      final job = await env.job(jobId);
      expect(job.state, AiJobState.failed);
      expect(job.attempts, 3);
      expect(job.error, contains('OCR found no text'));
      final err = (await env.message(jobId, AiMessageKind.error))!;
      expect(err.body, contains('3'));
      expect(await env.runner.runNext(), isFalse);
      expect(env.extractor.calls, 3);
    });

    test('a job interrupted 3 times is given up on pickup', () async {
      await env.init();
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.db.customStatement(
        "UPDATE ai_jobs SET state = 'running', attempts = 2 WHERE id = ?",
        [jobId],
      );
      expect(await env.runner.runNext(), isTrue, reason: 'giving up is work too');
      expect(await env.runner.runNext(), isFalse);
      final job = await env.job(jobId);
      expect(job.state, AiJobState.failed);
      expect(await env.message(jobId, AiMessageKind.error), isNotNull);
      expect(env.extractor.calls, 0);
    });
  });

  group('C. bazaar', () {
    test('a checklist note: items, herbs by the piece, the Базар action, cash TRY', () async {
      await env.init(autoMode: true);
      final seed = env.budget;
      Future<String> leaf(String n, double p, {bool piece = false}) => seed.saveCategory(
        CategoryInputLike.leaf(n, p, env.groupFood, env.tryAcc, env.tryAcc, piece: piece),
      );
      await leaf('Кабачки', 30);
      await leaf('Морква', 20);
      await leaf('Зелень', 20, piece: true);
      final now = DateTime.now().toUtc();
      final action = await env.actions.createAction(
        name: '🍓 Базар +Мама',
        startAt: now.subtract(const Duration(minutes: 3)),
        endAt: now.add(const Duration(minutes: 50)),
      );
      final sent = await env.chat.sendText(
        env.thread,
        '- [x] Кабачки 65/30=2,167\n- [x] Морква 20\n- [ ] Груші 80\n- [x] Зелень 20',
      );
      final jobId = sent.jobId!;
      expect((await env.job(jobId)).kind, AiJobKind.bazaar);
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.done);
      final txs = await env.transactions();
      expect(txs.length, 3);
      expect(txs.every((t) => t.actionId == action), isTrue, reason: 'T5');
      final byName = {for (final t in txs) t.name: t};
      expect(byName['Базар Кабачки']!.quantity, closeTo(2.167, 1e-9));
      expect(byName['Базар Морква']!.quantity, 1);
      expect(byName['Базар Зелень']!.quantity, 1);
      // cash TRY on both sides: the real market rate twice, never a placeholder 1
      expect(txs.every((t) => t.rateCount == 36 && t.rateInteract == 36), isTrue);
      expect(txs.every((t) => t.accountUseId == env.tryAcc), isTrue);
    });
  });

  group('C2. bazaar note with dates', () {
    test('one draft per date, each tied to the nearest Базар action and its time', () async {
      await env.init(autoMode: true);
      final seed = env.budget;
      Future<String> leaf(String n, double p, {bool piece = false}) => seed.saveCategory(
        CategoryInputLike.leaf(n, p, env.groupFood, env.tryAcc, env.tryAcc, piece: piece),
      );
      for (final n in ['Огірки', 'Помідори', 'Сир', 'Банани', 'Перець']) {
        await leaf(n, 50);
      }
      await leaf('Зелень', 20, piece: true);
      // 22.10: the Базар action that day (10:00-11:00 local = 07:00Z), and an
      // unrelated action at noon that must not take the purchase.
      final oct = await env.actions.createAction(
        name: '🍓 Базар',
        startAt: DateTime.utc(2026, 10, 22, 7),
        endAt: DateTime.utc(2026, 10, 22, 8),
      );
      await env.actions.createAction(
        name: 'Work',
        startAt: DateTime.utc(2026, 10, 22, 8, 30),
        endAt: DateTime.utc(2026, 10, 22, 10),
      );
      // 26.11: no Базар that day; the one on 25.11 is the nearest (±3 days).
      final nov = await env.actions.createAction(
        name: '🍓 Базар',
        startAt: DateTime.utc(2026, 11, 25, 6),
        endAt: DateTime.utc(2026, 11, 25, 7),
      );
      final sent = await env.chat.sendText(
        env.thread,
        'базар\n22.10.2026\n- [x] Огірки 15/20=0,75\n- [x] Огірки 10/10=1\n'
        '- [x] Помідори 50/50=1\n- [x] Сир 155\n- [x] Банани 200\n- [x] Сир 170\n'
        '- [x] Зелень 207\n\n26.11.2026\n- [x] Огірки 40/30=1,333\n'
        '- [x] Помідори 30/30=1\n- [x] Перець 50/50=1\n- [x] Банани 50/65=0,769',
      );
      final parentId = sent.jobId!;
      await env.drain();

      expect((await env.job(parentId)).state, AiJobState.done);
      final kids = [deriveId(parentId, 'job', 0), deriveId(parentId, 'job', 1)];
      for (final k in kids) {
        final j = await env.job(k);
        expect(j.kind, AiJobKind.bazaar);
        expect(j.state, AiJobState.done);
      }
      final first = await env.draft(kids[0]);
      final second = await env.draft(kids[1]);
      expect(first.lines, hasLength(7));
      expect(second.lines, hasLength(4));
      expect(first.json['action']['id'], oct);
      expect(second.json['action']['id'], nov);
      // The draft takes the action's time, not the message's.
      expect(DateTime.parse(first.json['at'] as String).toUtc(), DateTime.utc(2026, 10, 22, 7));
      expect(DateTime.parse(second.json['at'] as String).toUtc(), DateTime.utc(2026, 11, 25, 6));

      final txs = await env.transactions();
      expect(txs, hasLength(11));
      expect(txs.where((t) => t.actionId == oct), hasLength(7));
      expect(txs.where((t) => t.actionId == nov), hasLength(4));
    });

    test('no Базар within 3 days: a new action on that date', () async {
      await env.init(autoMode: true);
      await env.budget.saveCategory(
        CategoryInputLike.leaf('Морква', 20, env.groupFood, env.tryAcc, env.tryAcc),
      );
      await env.actions.createAction(
        name: '🍓 Базар',
        startAt: DateTime.utc(2026, 10, 10, 7),
        endAt: DateTime.utc(2026, 10, 10, 8),
      );
      final sent = await env.chat.sendText(env.thread, 'базар\n22.10.2026\n- [x] Морква 20');
      await env.drain();
      final d = await env.draft(sent.jobId!);
      expect(d.json['action']['new'], isTrue);
      // Local noon of 22.10 (Europe/Istanbul, UTC+3).
      expect(DateTime.parse(d.json['at'] as String).toUtc(), DateTime.utc(2026, 10, 22, 9));
    });
  });

  group('D. text', () {
    test('a transfer text writes the two linked transactions, undoable', () async {
      await env.init();
      final sent = await env.chat.sendText(env.thread, 'перевів 12582.50 з ФОП на Monobank');
      await env.drain();
      expect((await env.job(sent.jobId!)).state, AiJobState.done);
      final txs = await env.transactions();
      expect(txs.length, 2);
      expect(txs.map((t) => t.isIncome).toSet(), {true, false});
      expect(txs.map((t) => t.quantity).toSet(), {12582.5});
      expect(txs.every((t) => t.rateInteract == 44), isTrue, reason: 'each account real rate');
      expect(txs.map((t) => t.id).toSet(), {
        deriveId(sent.jobId!, 'transfer-out'),
        deriveId(sent.jobId!, 'transfer-in'),
      });
      final batchId = (await env.db.select(env.db.aiBatchesTable).getSingle()).id;
      final undo = await AiBatchService(env.db).undoBatch(batchId);
      expect(undo.transactions, 2);
      expect(await env.count('budget_transactions'), 0);
    });

    test('an unknown account name is a question, never a guess', () async {
      await env.init();
      final sent = await env.chat.sendText(env.thread, 'перевів 100 з Невідомий на Monobank');
      await env.drain();
      final job = await env.job(sent.jobId!);
      expect(job.state, AiJobState.done);
      expect(await env.count('budget_transactions'), 0);
      expect((await env.message(sent.jobId!, AiMessageKind.text))!.body, contains('Невідомий'));
    });

    test('a typed correction edits the pending draft; "так" confirms it', () async {
      await env.init();
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();

      final del = await env.chat.sendText(env.thread, 'видали рядок 1');
      await env.drain();
      expect((await env.job(del.jobId!)).state, AiJobState.done);
      var d = await env.draft(jobId);
      expect(d.lines[0]['skipped'], isTrue);
      expect(d.sum['ok'], isTrue, reason: 'the expected total drops with the line');
      expect((await env.job(jobId)).state, AiJobState.draftReady);

      final ok = await env.chat.sendText(env.thread, 'так');
      await env.drain();
      expect((await env.job(ok.jobId!)).state, AiJobState.done);
      expect((await env.job(jobId)).state, AiJobState.done);
      expect((await env.transactions()).length, 4);
      d = await env.draft(jobId);
      expect(d.lines.where((l) => l['committed'] == true).length, 4);
    });

    test('model: a typed correction is read into an intent; unparseable text asks', () async {
      await env.init(llm: llmClient());
      await bazaarAction();
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      llmServer.enqueueJson({
        'intent': 'set_category',
        'line': 1,
        'text': 'Курага',
        'number': null,
        'unit': null,
      });
      final fix = await env.chat.sendText(env.thread, 'перший рядок це курага');
      await env.drain();
      expect((await env.job(fix.jobId!)).state, AiJobState.done);
      final d = await env.draft(jobId);
      expect(d.lines[0]['category_name'], contains('Курага'));
      expect(d.lines[0]['snacks'], isFalse);

      // The model answers nonsense: a short question, nothing changes.
      llmServer.enqueueJson({'intent': 'dance', 'line': null, 'text': null, 'number': null, 'unit': null});
      final junk = await env.chat.sendText(env.thread, 'щось незрозуміле');
      await env.drain();
      final reply = (await env.message(junk.jobId!, AiMessageKind.text))!;
      expect(reply.body, contains('Не зрозумів'));
      expect(await env.count('budget_transactions'), 0);
    });

    test('text with no pending draft and no transfer asks what to do', () async {
      await env.init();
      final sent = await env.chat.sendText(env.thread, 'привіт');
      await env.drain();
      expect((await env.job(sent.jobId!)).state, AiJobState.done);
      expect((await env.message(sent.jobId!, AiMessageKind.text))!.body, contains('Не зрозумів'));
    });
  });

  group('A2. one message, several photos', () {
    // Photo 1 is a receipt (no hryvnia amount, no rate), photo 2 the bank screenshot.
    Object ocrFor(List<int> image) => image.first == 2
        ? ocrReply(['Monobank', 'Сума 361,64 ₴', 'У валюті 391,50 TL', 'курс 0,9237'])
        : ocrReply(['BIM', 'EKMEK KÖY 600G 64,00', 'TOPLAM 391,50 TL']);

    test('a receipt and its screenshot in one message record with the bank rate', () async {
      await env.init(autoMode: true, ocr: OcrClient(baseUrl: ocrServer.url));
      ocrServer.replyFor = ocrFor;
      await bazaarAction();
      env.extractor.receipt = receiptOf(e1Lines());
      final job = await env.sendPhotos([1, 2]);
      await env.drain();
      await env.confirm(job);
      expect((await env.job(job)).state, AiJobState.done, reason: (await env.job(job)).error);
      final txs = await env.transactions();
      expect(txs, hasLength(5));
      for (final t in txs) {
        expect(t.rateCount, 36);
        expect(t.rateInteract, closeTo(36 * 0.9237, 1e-6));
      }
      final mono = await (env.db.select(env.db.budgetAccountsTable)
            ..where((t) => t.id.equals(env.monoAcc)))
          .getSingle();
      expect(mono.rateToBase, 44, reason: 'a screenshot rate belongs to the transactions only');
      expect(await env.count('ai_batches'), 1, reason: 'one batch, not a receipt batch plus a rate batch');
      expect(env.extractor.calls, 1, reason: 'the screenshot is never read as a receipt');
      expect(env.stored, hasLength(2), reason: 'both originals go to the hub');
    });

    test('the order of the photos does not matter, and the draft shows the bank rate', () async {
      await env.init(ocr: OcrClient(baseUrl: ocrServer.url)); // draft-first
      ocrServer.replyFor = ocrFor;
      await bazaarAction();
      env.extractor.receipt = receiptOf(e1Lines());
      final job = await env.sendPhotos([2, 1]);
      await env.drain();
      expect((await env.job(job)).state, AiJobState.draftReady);
      expect((await env.draft(job)).json['fx_source'], 'screenshot');
      expect(await env.count('budget_transactions'), 0, reason: 'nothing is written before Confirm');
    });

    test('a receipt alone is still a receipt', () async {
      await env.init(autoMode: true, ocr: OcrClient(baseUrl: ocrServer.url));
      ocrServer.replyFor = ocrFor;
      await bazaarAction();
      env.extractor.receipt = receiptOf(e1Lines());
      final job = await env.sendPhotos([1]);
      await env.drain();
      await env.confirm(job);
      expect((await env.job(job)).state, AiJobState.done);
      final txs = await env.transactions();
      expect(txs, hasLength(5));
      expect(txs.first.rateInteract, isNot(closeTo(36 * 0.9237, 1e-3)), reason: 'market rate, no screenshot');
    });

    test('a screenshot alone is applied to the receipt recorded earlier', () async {
      await env.init(autoMode: true, ocr: OcrClient(baseUrl: ocrServer.url));
      ocrServer.replyFor = ocrFor;
      await bazaarAction();
      final earlier = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      await env.confirm(earlier);
      final job = await env.sendPhotos([2]);
      await env.drain();
      expect((await env.job(job)).state, AiJobState.done);
      for (final t in await env.transactions()) {
        expect(t.rateInteract, closeTo(36 * 0.9237, 1e-6));
      }
      expect(await env.count('ai_batches'), 2);
    });

    test('two receipts and two screenshots: one job per receipt, each with ITS screenshot', () async {
      await env.init(ocr: OcrClient(baseUrl: ocrServer.url)); // draft-first
      // Photos 1 and 3 are receipts, 2 and 4 their screenshots (4 comes first
      // for the second receipt's amount: 200,00 TL).
      ocrServer.replyFor = (image) => switch (image.first) {
        2 => ocrReply(['Сума 361,64 ₴', 'У валюті 391,50 TL', 'курс 0,9237']),
        4 => ocrReply(['Сума 180,00 ₴', 'У валюті 200,00 TL', 'курс 0,9000']),
        // A screenshot belongs to the receipt that prints its lira amount.
        1 => ocrReply(['BIM', 'TOPLAM 391,50 TL']),
        _ => ocrReply(['BIM', 'TOPLAM 200,00 TL']),
      };
      await bazaarAction();
      env.extractor.queue
        ..add(receiptOf(e1Lines())) // 391,50
        ..add(receiptOf([rl('SAKA SU', 200.0)])); // 200,00
      final parent = await env.sendPhotos([1, 4, 3, 2]); // shuffled on purpose
      await env.drain();

      expect((await env.job(parent)).state, AiJobState.done);
      expect((await env.message(parent, AiMessageKind.text))!.body, contains('2 чеків'));
      final first = deriveId(parent, 'job', 0);
      final second = deriveId(parent, 'job', 1);
      for (final id in [first, second]) {
        expect((await env.job(id)).kind, AiJobKind.receipt);
        expect(
          {(await env.job(id)).state},
          anyOf({AiJobState.draftReady}, {AiJobState.needsInput}),
          reason: 'its own draft, waiting for Confirm',
        );
      }
      Map<String, dynamic> shotOf(DraftCardView d) =>
          Map<String, dynamic>.from((d.json['overrides'] as Map)['screenshot'] as Map);
      final a = await env.draft(first);
      final b = await env.draft(second);
      expect(a.json['fx_source'], 'screenshot');
      expect(b.json['fx_source'], 'screenshot');
      expect(shotOf(a)['count'], 391.5, reason: 'the 391,50 screenshot belongs to the 391,50 receipt');
      expect(shotOf(b)['count'], 200.0);
      expect(await env.count('budget_transactions'), 0, reason: 'nothing before Confirm');
      expect(env.extractor.calls, 2);
      expect(env.stored, hasLength(4), reason: 'all four originals end up on the hub');
    });

    test('splitting a message twice creates the child jobs only once', () async {
      await env.init(autoMode: true, ocr: OcrClient(baseUrl: ocrServer.url));
      ocrServer.replyFor = ocrFor;
      env.extractor.receipt = receiptOf(e1Lines());
      final parent = await env.sendPhotos([1, 3]);
      await env.drain();
      await env.db.customStatement("UPDATE ai_jobs SET state = 'queued' WHERE id = '$parent'");
      await env.drain();
      expect(await env.count('ai_jobs', "kind = 'receipt'"), 2);
    });

    test('several screenshots alone become one screenshot job each', () async {
      await env.init(autoMode: true, ocr: OcrClient(baseUrl: ocrServer.url));
      ocrServer.replyFor = (_) => ocrReply(['Сума 100,00 ₴', 'У валюті 110,00 TL', 'курс 0,9091']);
      final parent = await env.sendPhotos([2, 4]);
      await env.drain();
      expect((await env.job(parent)).state, AiJobState.done);
      // No receipt was recorded: each one is a purchase draft of its own.
      expect(await env.count('ai_jobs', "kind = 'screenshot' AND state IN ('needs_input', 'draft_ready')"), 2);
    });

    test('bug 2026-11-10: the message names screenshots by their sums', () async {
      await env.init(ocr: OcrClient(baseUrl: ocrServer.url));
      ocrServer.replyFor = (bytes) => bytes.first == 2
          ? ocrReply(['MIGROS', 'Сума 100,00 ₴', 'У валюті 110,00 TL', 'курс 0,9091'])
          : ocrReply(['BITAKSI', 'Сума 200,00 ₴', 'У валюті 220,00 TL', 'курс 0,9091']);
      await env.sendPhotos([2, 4], caption: 'таксі 220, вода 110');
      await env.drain();
      final kids = await (env.db.select(env.db.aiJobsTable)
            ..where((t) => t.kind.equals(AiJobKind.screenshot))
            ..orderBy([(t) => OrderingTerm(expression: t.id)]))
          .get();
      expect(kids, hasLength(2));
      final names = {
        for (final k in kids) (await env.draft(k.id)).lines.single['amount']: (await env.draft(k.id)).lines.single['name'],
      };
      expect(names, {110.0: 'вода', 220.0: 'таксі'});
    });

    test('without an OCR service every photo is read as a receipt', () async {
      await env.init(autoMode: true);
      await bazaarAction();
      env.extractor.receipt = receiptOf(e1Lines());
      final job = await env.sendPhotos([1]);
      await env.drain();
      await env.confirm(job);
      expect((await env.job(job)).state, AiJobState.done);
      expect(await env.count('budget_transactions'), 5);
    });
  });

  group('A3. the message steers photographed receipts (bug 2026-11-18)', () {
    const said = 'занеси тут все в подарунки (для рідних). в транзакціях вкажи що '
        '(квіти/пакет/засоби для догляду) та що це для Маришки';
    Map<String, dynamic> planReply({String? category = 'подарунки (для рідних)'}) => {
      'category': category,
      'recipient': 'Маришки',
      'receipts': [
        {'n': 1, 'item': 'засоби для догляду'},
        {'n': 2, 'item': 'пакет'},
      ],
    };

    Future<void> setUpTwoReceipts({bool withGroup = true}) async {
      await env.init(llm: llmClient(), ocr: OcrClient(baseUrl: ocrServer.url));
      ocrServer.replyFor = (_) => ocrReply(['ROSSMANN', 'EL VE 139,00', 'TOPLAM 139,00']);
      if (withGroup) {
        // A real group has categories in it.
        final seed = Seed(env.db);
        final gifts = await seed.group('🎁 Подарунки');
        await seed.leaf('🧸 Іграшки', price: 300, parentId: gifts, unit: BudgetUnit.piece);
      }
      env.extractor.queue
        ..add(receiptOf([rl('EL VE', 139.0), rl('VUCUT SC', 259.0), rl('SPREY', 189.0)], merchant: 'ROSSMANN'))
        ..add(receiptOf([rl('POSET', 1.0)], merchant: 'ROSSMANN'));
    }

    Future<List<BudgetCategory>> newLeaves() async => [
      for (final c in await env.db.select(env.db.budgetCategoriesTable).get())
        if (c.name.contains('Подарунки (для рідних)')) c,
    ];

    test('a missing category goes in the matching group: one shared leaf, no questions, named lines', () async {
      await setUpTwoReceipts();
      llmServer.enqueueJson(planReply());
      final parent = await env.sendPhotos([1, 3], caption: said);
      await env.drain();
      final first = deriveId(parent, 'job', 0);
      final second = deriveId(parent, 'job', 1);
      for (final id in [first, second]) {
        expect(await env.messages(id, AiMessageKind.question), isEmpty, reason: 'no cat: / weight: questions');
        final d = await env.draft(id);
        for (final l in d.lines) {
          expect(l['category_name'], contains('Подарунки (для рідних)'));
          expect(l['unit'], 'piece');
          expect(l['quantity'], 1);
          expect(l['new_category'], isTrue);
          expect(l['questions'], isEmpty);
        }
      }
      expect(await env.count('budget_transactions'), 0, reason: 'nothing before Confirm');
      await env.confirm(first);
      await env.confirm(second);
      expect((await env.job(first)).state, AiJobState.done, reason: (await env.job(first)).error);
      expect((await env.job(second)).state, AiJobState.done, reason: (await env.job(second)).error);

      final leaves = await newLeaves();
      expect(leaves, hasLength(1), reason: 'both receipts share the one new leaf');
      final group = (await env.db.select(env.db.budgetCategoriesTable).get()).firstWhere((c) => c.name.contains('Подарунки') && !c.name.contains('для рідних'));
      expect(leaves.single.parentId, group.id);
      final txs = await env.transactions();
      expect(txs, hasLength(4));
      expect(txs.every((t) => t.categoryId == leaves.single.id), isTrue);
      final names = txs.map((t) => t.name).toList();
      expect(names.where((n) => n.startsWith('ROSSMANN засоби для догляду для Маришки: ')), hasLength(3));
      expect(names, contains('ROSSMANN пакет для Маришки'), reason: 'a one-line receipt drops ": line name"');
    });

    test('no matching group: a top-level leaf', () async {
      await setUpTwoReceipts(withGroup: false);
      llmServer.enqueueJson(planReply());
      final parent = await env.sendPhotos([1, 3], caption: said);
      await env.drain();
      final first = deriveId(parent, 'job', 0);
      await env.confirm(first);
      expect((await env.job(first)).state, AiJobState.done, reason: (await env.job(first)).error);
      final leaves = await newLeaves();
      expect(leaves, hasLength(1));
      expect(leaves.single.parentId, isNull);
      expect((await env.transactions()).every((t) => t.categoryId == leaves.single.id), isTrue);
    });

    test('an existing leaf is forced on the line and its pick is not learned', () async {
      await env.init(llm: llmClient(), ocr: OcrClient(baseUrl: ocrServer.url));
      ocrServer.replyFor = (_) => ocrReply(['ROSSMANN', 'EL VE 139,00', 'TOPLAM 139,00']);
      final seed = Seed(env.db);
      final gifts = await seed.group('🎁 Подарунки');
      final leaf = await seed.leaf('🎁 Подарунки (для рідних)', price: 139, parentId: gifts, unit: BudgetUnit.piece);
      await seed.leaf('🧸 Іграшки', price: 300, parentId: gifts, unit: BudgetUnit.piece);
      env.extractor.receipt = receiptOf([rl('EL VE', 139.0)], merchant: 'ROSSMANN');
      llmServer.enqueueJson(planReply());
      final aliasesBefore = await env.count('product_aliases');
      final job = await env.sendPhotos([1], caption: said);
      await env.drain();
      expect(await env.messages(job, AiMessageKind.question), isEmpty);
      await env.confirm(job);
      expect((await env.job(job)).state, AiJobState.done, reason: (await env.job(job)).error);
      final tx = (await env.transactions()).single;
      expect(tx.categoryId, leaf);
      expect(tx.name, startsWith('ROSSMANN'));
      expect(await env.count('product_aliases'), aliasesBefore, reason: 'the category came from the message');
    });

    test('an amount-only line name takes the shop of the paired screenshot, never a currency category', () async {
      await env.init(llm: llmClient(), ocr: OcrClient(baseUrl: ocrServer.url));
      ocrServer.replyFor = (bytes) => bytes.first == 2
          ? ocrReply(['ROYAL CICEKCILIK', 'Сума 912,47 ₴', 'У валюті 1 000,00 TL', 'курс 0,9124'])
          : ocrReply(['Alanya VD', '*1.000,00', 'TOPLAM']);
      final seed = Seed(env.db);
      await seed.leaf('💰 (TL) Повернути борг', price: 1, unit: BudgetUnit.piece);
      env.extractor.receipt = ExtractedReceipt(
        total: 1000,
        tenders: [Tender(method: 'card', last4: '6141', amount: 1000)],
        terminalDatetimeLocal: '2026-10-08T19:40:00',
        lines: [rl('1.000,00 TL', 1000.0)],
      );
      llmServer.enqueueJson(planReply(category: 'квіти'));
      final job = await env.sendPhotos([1, 2], caption: said);
      await env.drain();
      final d = await env.draft(job);
      expect(d.json['merchant'], 'ROYAL CICEKCILIK');
      expect(d.lines.single['name'], 'ROYAL CICEKCILIK');
      expect(d.lines.single['category_name'], isNot(contains('Повернути борг')));
      await env.confirm(job);
      expect((await env.transactions()).single.name, 'ROYAL CICEKCILIK засоби для догляду для Маришки');
    });

    test('a junk model reply leaves the receipt on its usual way', () async {
      await env.init(llm: llmClient(), ocr: OcrClient(baseUrl: ocrServer.url));
      ocrServer.replyFor = (_) => ocrReply(['BIM', 'EKMEK KOY 600G 64,00', 'TOPLAM 64,00']);
      await bazaarAction();
      env.extractor.receipt = receiptOf([rl('EKMEK KÖY 600G', 64.0)]);
      llmServer.enqueueContent('this is not json at all');
      final job = await env.sendPhotos([1], caption: said);
      await env.drain();
      final d = await env.draft(job);
      expect(d.lines.single['category_name'], contains('Хліб'), reason: 'the learned alias, as before');
      expect((d.json['overrides'] as Map).containsKey('message_plan'), isFalse);
    });
  });

  group('B. screenshot', () {
    test('a late bank screenshot recomputes the rates as a new undoable batch', () async {
      await env.init(
        autoMode: true,
        ocr: OcrClient(baseUrl: ocrServer.url),
      );
      await bazaarAction();
      final receiptJob = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      await env.confirm(receiptJob);
      expect((await env.job(receiptJob)).state, AiJobState.done);
      final rateBefore = {
        for (final t in await env.transactions()) t.id: t.rateInteract,
      };

      ocrServer.reply = ocrReply([
        'Monobank',
        'Сума 361,64 ₴',
        'У валюті 391,50 TL',
        'курс 0,9237',
      ]);
      final shot = await env.sendScreenshot();
      await env.drain();
      final job = await env.job(shot);
      expect(job.state, AiJobState.done, reason: job.error ?? (await env.message(shot, AiMessageKind.text))?.body);
      final txs = await env.transactions();
      expect(txs.every((t) => t.rateCount == 36), isTrue);
      for (final t in txs) {
        expect(t.rateInteract, closeTo(36 * 0.9237, 1e-6));
      }
      final mono = await (env.db.select(env.db.budgetAccountsTable)
            ..where((t) => t.id.equals(env.monoAcc)))
          .getSingle();
      expect(mono.rateToBase, 44, reason: 'a screenshot rate belongs to the transactions only');
      expect(await env.count('ai_batches'), 2);
      final items = await env.db.select(env.db.aiBatchItemsTable).get();
      expect(items.where((i) => i.op == AiOp.update).length, 5);
      expect((await env.message(shot, AiMessageKind.result))!.body, contains('0.9237'));

      // Undoing the screenshot batch puts the previous rates back.
      final batch = await (env.db.select(env.db.aiBatchesTable)
            ..where((t) => t.jobId.equals(shot)))
          .getSingle();
      await AiBatchService(env.db).undoBatch(batch.id);
      for (final t in await env.transactions()) {
        expect(t.rateInteract, rateBefore[t.id]);
      }
    });

    // Bug 2026-11-10 (img_1): a screenshot alone got "Спочатку надішліть чек".
    test('a screenshot with no recorded receipt is a purchase draft of its merchant', () async {
      await env.init(ocr: OcrClient(baseUrl: ocrServer.url));
      await env.aliases.remember('MIGROS KONYAALTI', categoryId: env.water);
      await env.rules.set('card.default', {'account_id': env.monoAcc});
      ocrServer.reply = ocrReply([
        'MIGROS KONYAALTI',
        '9 листопада 2026, 18:05',
        'Сума 100,00 ₴',
        'У валюті 110,00 TL',
        'курс 0,9091',
      ]);
      final shot = await env.sendScreenshot();
      await env.drain();
      expect((await env.job(shot)).state, AiJobState.draftReady);
      expect(await env.message(shot, AiMessageKind.text), isNull);
      final line = (await env.draft(shot)).lines.single;
      expect(line['name'], 'MIGROS KONYAALTI');
      expect(line['amount'], 110.0);
      expect(line['category_id'], env.water);
      await env.confirm(shot);
      final tx = (await env.transactions()).single;
      expect(tx.accountCountId, env.tryAcc);
      expect(tx.accountUseId, env.monoAcc);
      expect(tx.rateInteract, closeTo(36 * 100 / 110, 1e-3));
      expect(tx.occurredAt, startsWith('2026-11-09'));
    });

    // Bug 2026-11-10 img_2: "кафе і ресторани. 150 лір - сувеніри" over five
    // screenshots: the 150 TL one is souvenirs, the rest restaurants.
    test('the message names a category group: asked inside it, never guessed', () async {
      final llmServer = await MockLlmServer.start();
      addTearDown(llmServer.close);
      await env.init(
        ocr: OcrClient(baseUrl: ocrServer.url),
        llm: LlmClient(baseUrl: llmServer.url, model: 'm', maxRetries: 0, retryBaseDelay: Duration.zero),
      );
      await env.rules.set('card.default', {'account_id': env.monoAcc});
      final seed = Seed(env.db);
      final cafes = await seed.group('🍽 Кафе та ресторани');
      final cafe = await seed.leaf('Кафе', price: 1, parentId: cafes, unit: BudgetUnit.piece);
      final rest = await seed.leaf('Ресторани', price: 1, parentId: cafes, unit: BudgetUnit.piece);
      llmServer.enqueueJson({'items': <Object>[]}); // "сувеніри": the model is asked
      ocrServer.replyFor = (bytes) => switch (bytes.first) {
        2 => ocrReply(['Sunset Cafe', 'nmctonana2026,19:47', 'Сума 138,29 ₴', 'У валюті 150,00 TL', 'курс 0,9219']),
        4 => ocrReply(['Sunset Cafe', 'Сума 1 262,93 ₴', 'У валюті 1 370,00 TL', 'курс 0,9219']),
        _ => ocrReply(['Kebap Evi', 'Сума 737,52 ₴', 'У валюті 800,00 TL', 'курс 0,9219']),
      };
      await env.sendPhotos([2, 4, 6], caption: 'кафе і ресторани. 150 лір - сувеніри');
      await env.drain();
      final kids = await (env.db.select(env.db.aiJobsTable)
            ..where((t) => t.kind.equals(AiJobKind.screenshot)))
          .get();
      expect(kids, hasLength(3));
      final byAmount = <double, String>{};
      for (final k in kids) {
        byAmount[(await env.draft(k.id)).lines.single['amount'] as double] = k.id;
      }
      expect((await env.draft(byAmount[150.0]!)).lines.single['name'], 'сувеніри');
      // Its date line lost the day: the time is read, the day must be checked.
      final souvenirNotes = (await env.draft(byAmount[150.0]!)).notes.join(' ');
      expect(souvenirNotes, contains('День на скріншоті не прочитано'));
      expect(souvenirNotes, isNot(contains('Час чека не прочитано')));
      expect((await env.draft(byAmount[800.0]!)).notes.join(' '), contains('Час чека не прочитано'));
      expect(llmServer.chatRequests, hasLength(1), reason: 'only the souvenirs line goes to the model');
      for (final amount in [1370.0, 800.0]) {
        final job = byAmount[amount]!;
        expect((await env.draft(job)).lines.single['name'], 'кафе і ресторани');
        final q = (jsonDecode((await env.message(job, AiMessageKind.question))!.contentJson)['questions'] as List)
            .single as Map;
        expect(q['option_ids'], [cafe, rest, 'create:$cafes']);
      }

      // Picking Ресторани is not learned: the next "кафе і ресторани" asks again.
      final job = byAmount[1370.0]!;
      final qm = (await env.message(job, AiMessageKind.question))!;
      await env.chat.answerQuestion(qm.id, 'cat:0', 'Ресторани', optionId: rest);
      await env.drain();
      expect((await env.draft(job)).lines.single['category_id'], rest);
      await env.confirm(job);
      final again = await env.sendPhotos([8], caption: 'кафе і ресторани');
      await env.drain();
      expect((await env.draft(again)).lines.single['category_id'], isNull);
      expect(await env.message(again, AiMessageKind.question), isNotNull);
    });

    test('the message names the purchase; a confirmed merchant is remembered', () async {
      await env.init(ocr: OcrClient(baseUrl: ocrServer.url));
      await env.rules.set('card.default', {'account_id': env.monoAcc});
      ocrServer.replyFor = (bytes) => bytes.first == 7
          ? ocrReply(['KAHVE DUNYASI', 'Сума 109,09 ₴', 'У валюті 120,00 TL', 'курс 0,9091'])
          : ocrReply(['KAHVE DUNYASI', 'Сума 100,00 ₴', 'У валюті 110,00 TL', 'курс 0,9091']);

      // No caption, nothing known: the merchant's line asks for its category.
      final first = await env.sendPhotos([3]);
      await env.drain();
      final d = await env.draft(first);
      expect(d.lines.single['name'], 'KAHVE DUNYASI');
      expect(d.lines.single['category_id'], isNull);
      await env.chat.confirmDraft(d.messageId, edits: [LineEdit(index: 0, categoryId: env.snacks)]);
      await env.drain();
      expect(await env.count('budget_transactions'), 1);

      // The same merchant again: the category comes from memory.
      final second = await env.sendPhotos([5]);
      await env.drain();
      expect((await env.draft(second)).lines.single['category_id'], env.snacks);

      // A caption wins over the merchant; naming a plain category picks it.
      final coffee = await Seed(env.db).leaf('☕ Кава', price: 100, parentId: env.groupFood, unit: BudgetUnit.piece);
      final third = await env.sendPhotos([7], caption: 'кава');
      await env.drain();
      final line = (await env.draft(third)).lines.single;
      expect(line['name'], 'кава');
      expect(line['category_id'], coffee);
      expect(await env.message(third, AiMessageKind.question), isNull);
    });
  });

  // Bug 2026-11-09: the hub's OCR service was not running; the job burned its 3
  // attempts within seconds and failed for good, without a working Retry.
  // 2026-11-10: a refused service is started by the hub and the step runs once
  // more; if it cannot be started the job fails at once (no waiting), and only
  // the model's own processing may take up to 3 h.
  group('E. unreachable OCR service / model server, Retry', () {
    const refused = AiUnreachableException('http://127.0.0.1:1/ocr: SocketException: refused');

    /// OCR "runs" on a closed port; the extractor reports it unreachable.
    Future<void> initDown(Future<bool> Function({required bool ocr})? startService) async {
      await env.init(ocr: OcrClient(baseUrl: 'http://127.0.0.1:1'), startService: startService);
      env.extractor.error = refused;
    }

    test('the hub starts the refused service and the same step runs once more, no attempt spent', () async {
      final asked = <bool>[];
      final shown = <String>[];
      late String jobId;
      await initDown(({required ocr}) async {
        asked.add(ocr);
        shown.add((await env.message(jobId, AiMessageKind.status))!.body);
        env.extractor.error = null; // it is up now
        return true;
      });
      jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      expect(asked, [true], reason: 'the OCR service, once');
      final job = await env.job(jobId);
      expect(job.attempts, 0);
      expect(await env.message(jobId, AiMessageKind.draft), isNotNull);
      expect(await env.message(jobId, AiMessageKind.error), isNull);
      expect(shown, [startsWith("Starting the hub's OCR service · ")]);
    });

    for (final how in ['cannot be started', 'no launcher', 'refused again after a start']) {
      test('fails at once with Retry when the service $how', () async {
        var starts = 0;
        await initDown(switch (how) {
          'no launcher' => null,
          'cannot be started' => ({required ocr}) async {
            starts++;
            return false;
          },
          _ => ({required ocr}) async {
            starts++;
            return true; // "up", but the call is refused again
          },
        });
        final jobId = await env.sendReceipt(receiptOf(e1Lines()));
        await env.drain();
        expect(starts, how == 'no launcher' ? 0 : 1);
        final job = await env.job(jobId);
        expect(job.state, AiJobState.failed);
        expect(job.attempts, 0);
        final err = (await env.message(jobId, AiMessageKind.error))!;
        expect(err.body, contains('OCR'));
        expect(err.body, contains('не зміг його запустити'));
        expect(jsonDecode(err.contentJson)['retryable'], isTrue);
      });
    }

    test('a model server that is refused is named as such', () async {
      await env.init(ocr: OcrClient(baseUrl: 'http://127.0.0.1:1'));
      env.extractor.error = const AiUnreachableException(
        'http://127.0.0.1:11434/v1/chat/completions: SocketException: refused',
      );
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      expect((await env.message(jobId, AiMessageKind.error))!.body, contains('Сервер моделі (Ollama)'));
    });

    test('a timeout after 3 h of processing fails at once; a shorter one costs an attempt', () async {
      var now = DateTime.utc(2026, 11, 10, 1);
      await env.init(clock: () => now);
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      env.extractor.error = const AiTimeoutException('no complete reply within 600 s');
      env.extractor.onExtract = () async => now = now.add(const Duration(minutes: 10));
      expect(await env.runner.runNext(), isTrue);
      var job = await env.job(jobId);
      expect(job.state, AiJobState.queued);
      expect(job.attempts, 1);

      env.extractor.onExtract = () async => now = now.add(kModelProcessingLimit);
      await env.drain();
      job = await env.job(jobId);
      expect(job.state, AiJobState.failed);
      expect(job.attempts, 1, reason: 'failed by the limit, not by attempts');
      final err = (await env.message(jobId, AiMessageKind.error))!;
      expect(err.body, contains('понад 3 год'));
      expect(jsonDecode(err.contentJson)['retryable'], isTrue);
    });

    test('Retry requeues a failed photo job, removes its error card, runs it', () async {
      await env.init();
      env.extractor.error = const ReceiptExtractionException('OCR found no text');
      final jobId = await env.sendReceipt(receiptOf(e1Lines()));
      await env.drain();
      expect((await env.job(jobId)).state, AiJobState.failed);
      final err = (await env.message(jobId, AiMessageKind.error))!;
      expect(jsonDecode(err.contentJson)['retryable'], isTrue, reason: 'the photo is still here');

      await env.chat.retryJob(jobId);
      env.extractor.error = null;
      expect(await env.runner.runNext(), isTrue, reason: 'applying a Retry is work');
      final job = await env.job(jobId);
      expect(job.state, AiJobState.queued);
      expect(job.attempts, 0);
      expect(job.error, isNull);
      expect(await env.message(jobId, AiMessageKind.error), isNull);

      await env.drain();
      expect(await env.message(jobId, AiMessageKind.draft), isNotNull);
      final retry = await (env.db.select(env.db.aiMessagesTable)
            ..where((t) => t.kind.equals(AiMessageKind.retry)))
          .getSingle();
      expect(jsonDecode(retry.contentJson)['handled'], isTrue);

      // A second Retry of a job that is no longer failed changes nothing.
      final before = await env.job(jobId);
      await env.chat.retryJob(jobId);
      expect(await env.runner.runNext(), isTrue);
      expect((await env.job(jobId)).state, before.state);
      expect(await env.runner.runNext(), isFalse);
    });
  });
}
