// Two screenshots that are one conversion between own accounts: -200 $ out of
// a dollar card, +9 026.87 ₴ into a hryvnia one. The OCR texts are invented
// look-alikes (the incoming one is the top-up of ai_bank_screens_runner_test).
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/core/ids.dart';
import 'package:livenow/data/ai/llm_client.dart';
import 'package:livenow/data/ai/ocr_client.dart';
import 'package:livenow/domain/ai/ai_protocol.dart';
import 'package:livenow/domain/postpone_rules.dart';

import '../../data/ai/mock_llm_server.dart';
import 'ai_runner_support.dart';

List<String> _rows(String text) => text.split('\n');

final _usdOut = _rows(
  '16:09\nОбмін валюти\n18 листопада 2026, 22:18\n-200.00 \$\n≈ 9 026.87 ₴\nЗалишок\n120.00 \$',
);
final _topUp = _rows(
  '16:091\n3 rpMBHeBoro paxyHKy XYZ\nOnOBHeHHA KapTKW\n18ncTonaqa2026,22:19\n'
  '9 026.87 会\nOnncTa#TerW\n3aBaHTaKWTwpann\n3anMWok\n7701.20号\n'
  'BinkpMTW eno3WT\nocTaBWTW 3anMTaHHy',
);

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

  /// Sends the two screenshots; the model pairs them. Returns the conversion
  /// job's id and the dollar account.
  Future<({String job, String usd})> sendPair() async {
    await env.init(ocr: OcrClient(baseUrl: ocrServer.url), llm: llmClient());
    final usd = await env.budget.saveAccount(
      name: 'Mono USD',
      currency: 'USD',
      rateToBase: 1,
    );
    ocrServer.replyFor = (image) => ocrReply(image.first == 2 ? _usdOut : _topUp);
    llmServer.enqueueJson({
      'pairs': [
        {
          'out': 1,
          'in': 2,
          'out_amount': 200,
          'out_currency': 'USD',
          'in_amount': 9026.87,
          'in_currency': 'UAH',
        },
      ],
    });
    final parent = await env.sendPhotos([2, 4]);
    await env.drain();
    expect((await env.job(parent)).state, AiJobState.done);
    final conv = deriveId(parent, 'conversion', 0);
    final j = await env.job(conv);
    expect(j.kind, AiJobKind.conversion);
    expect(j.state, AiJobState.needsInput, reason: 'waits for the Confirm');
    expect(await env.count('budget_transactions'), 0);
    return (job: conv, usd: usd);
  }

  Future<void> answer(String jobId, String questionId, String text, String optionId) async {
    final q = (await env.messages(jobId, AiMessageKind.question)).last;
    await env.chat.answerQuestion(q.id, questionId, text, optionId: optionId);
  }

  test('a dollar-out and a hryvnia-in screenshot: one transfer after Confirm', () async {
    final s = await sendPair();
    // Two hryvnia accounts: asks which one got the money, and for the Confirm.
    await answer(s.job, 'conv_to', 'Monobank', env.monoAcc);
    await answer(s.job, 'conv_ok', 'Записати', 'yes');
    await env.drain();

    expect((await env.job(s.job)).state, AiJobState.done);
    final txs = await env.transactions();
    expect(txs, hasLength(2));
    final out = txs.singleWhere((t) => !t.isIncome);
    final inn = txs.singleWhere((t) => t.isIncome);
    expect(out.accountUseId, s.usd);
    expect(out.quantity * out.unitPrice, closeTo(200, 1e-9));
    expect(inn.accountUseId, env.monoAcc);
    expect(inn.quantity * inn.unitPrice, closeTo(9026.87, 1e-9));
  });

  test('"these are separate" turns both into screenshot jobs of their own', () async {
    final s = await sendPair();
    await answer(s.job, 'conv_ok', 'Це окремі операції', 'no');
    expect(await env.runner.runNext(), isTrue);
    expect((await env.job(s.job)).state, AiJobState.done);
    for (var i = 0; i < 2; i++) {
      expect((await env.job(deriveId(s.job, 'shot', i))).kind, AiJobKind.screenshot);
    }
    expect(await env.count('budget_transactions'), 0);
  });

  test('a receipt-only message never asks the model about conversions', () async {
    await env.init(ocr: OcrClient(baseUrl: ocrServer.url), llm: llmClient());
    ocrServer.replyFor = (_) => ocrReply(['BIM', 'EKMEK KOY 600G 64,00', 'TOPLAM 64,00 TL']);
    await env.sendPhotos([2, 4]);
    await env.drain();
    final kinds = (await env.db.select(env.db.aiJobsTable).get()).map((j) => j.kind);
    expect(kinds, isNot(contains(AiJobKind.conversion)));
  });
}
