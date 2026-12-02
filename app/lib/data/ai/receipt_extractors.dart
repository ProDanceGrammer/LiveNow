/// The [ReceiptExtractor] implementations. Only [OcrLlmExtractor] runs on the CPU
/// hub; [VlmExtractor] needs a vision model (mock-tested until a GPU or enough RAM
/// exists); [HybridExtractor] compares the two.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../../domain/ai/extracted_receipt.dart';
import '../../domain/ai/receipt_extractor.dart';
import '../../domain/ai/receipt_row_builder.dart';
import 'llm_client.dart';
import 'ocr_client.dart';
import 'receipt_checks.dart';

/// OCR text -> text model with the receipt schema -> arithmetic repair.
class OcrLlmExtractor implements ReceiptExtractor, ModelPhaseSource {
  OcrLlmExtractor({
    required this.ocr,
    required this.llm,
    this.cancel,
    this.onUnbalanced,
  });

  final OcrClient ocr;
  final LlmClient llm;
  final AiCancelToken? cancel;

  /// Called with the OCR boxes and the final reading when the lines still do not
  /// add up to the printed total (the hub saves them for replay, see `OcrDump`).
  final Future<void> Function(
    List<ReceiptWord> words,
    String ocrText,
    ExtractedReceipt receipt,
  )?
  onUnbalanced;

  /// Called right before the model reads the rows (not called when the
  /// program's own reading already adds up).
  @override
  Future<void> Function()? onModelStart;

  @override
  Future<ExtractedReceipt> extract(Uint8List image, {String? mime}) async =>
      (await extractWithText(image, mime: mime)).receipt;

  /// Like [extract], also returns the OCR text (the hybrid reconciles against it).
  Future<({ExtractedReceipt receipt, String ocrText})> extractWithText(
    Uint8List image, {
    String? mime,
  }) async {
    // Sequential on purpose: OCR finishes before the model loads (8 GB RAM).
    final read = await ocr.ocr(image, mime: mime, cancel: cancel);
    if (read.isEmpty) {
      throw const ReceiptExtractionException('OCR found no text in the picture');
    }
    // The program reads the printed rows itself (tilt-corrected, summed against
    // the printed total). A reading that adds up needs no model, so it cannot
    // invent a total; otherwise the model gets the rebuilt rows, not the glued ones.
    final rebuilt = rebuildReceipt(read.words);
    if (rebuilt != null && rebuilt.consistent) {
      return (receipt: rebuilt.receipt, ocrText: rebuilt.text);
    }
    final text = rebuilt?.text ?? read.text;
    await onModelStart?.call();
    final messages = [
      LlmMessage.system(receiptExtractionSystemPrompt),
      LlmMessage.user(receiptExtractionUserPrompt(text)),
    ];
    var receipt = await _ask(llm, messages, cancel);
    receipt = soleLineTakesTotal(repairArithmetic(receipt, ocrText: text), text);
    if (sumMismatch(receipt)) {
      receipt = await _retryOnce(llm, messages, receipt, cancel, ocrText: text);
    }
    receipt = dropEmbeddedLast4(cleanReceiptNames(receipt), text);
    // Deterministic first: the model never makes a reading worse. When the
    // program's own rows are at least as close to the printed total, keep them.
    if (rebuilt != null) {
      final total = rebuilt.receipt.total ?? receipt.total;
      double gap(ExtractedReceipt r) =>
          total == null ? double.infinity : ((linesSum(r) ?? 0) - total).abs();
      receipt = gap(rebuilt.receipt) <= gap(receipt)
          ? fillGaps(copyReceipt(rebuilt.receipt, total: total), receipt)
          : fillGaps(receipt, rebuilt.receipt);
    }
    if (sumMismatch(receipt)) await onUnbalanced?.call(read.words, text, receipt);
    return (receipt: receipt, ocrText: text);
  }
}

/// [win] with what it lacks (shop, date and time, total, payments) taken from
/// the reading that lost: each reading often has what the other missed.
ExtractedReceipt fillGaps(ExtractedReceipt win, ExtractedReceipt other) => ExtractedReceipt(
  merchant: win.merchant ?? other.merchant,
  invoiceDatetimeLocal: win.invoiceDatetimeLocal ?? other.invoiceDatetimeLocal,
  terminalDatetimeLocal: win.terminalDatetimeLocal ?? other.terminalDatetimeLocal,
  currency: win.currency,
  total: win.total ?? other.total,
  tenders: win.tenders.isEmpty ? other.tenders : win.tenders,
  lines: win.lines,
  overallConfidence: win.overallConfidence,
  lowConfidenceFields: win.lowConfidenceFields,
);

/// A vision model reads the picture directly (image as a base64 `image_url`).
class VlmExtractor implements ReceiptExtractor {
  VlmExtractor({required this.llm, this.cancel});

  final LlmClient llm;
  final AiCancelToken? cancel;

  @override
  Future<ExtractedReceipt> extract(Uint8List image, {String? mime}) async {
    final messages = [
      LlmMessage.system(receiptExtractionSystemPrompt),
      LlmMessage.userWithImage(
        receiptVisionUserPrompt,
        image,
        mime: mime ?? 'image/jpeg',
      ),
    ];
    var receipt = repairArithmetic(await _ask(llm, messages, cancel));
    if (sumMismatch(receipt)) receipt = await _retryOnce(llm, messages, receipt, cancel);
    return cleanReceiptNames(receipt);
  }
}

/// Runs OCR + text model and, when a [vlm] is configured, the vision model too.
/// Where both read the same line, a number that also appears in the OCR text
/// wins; every disagreement is listed in `lowConfidenceFields`. Without a [vlm]
/// it is just the OCR + text model.
class HybridExtractor implements ReceiptExtractor, ModelPhaseSource {
  HybridExtractor({required this.primary, this.vlm});

  final OcrLlmExtractor primary;
  final VlmExtractor? vlm;

  @override
  set onModelStart(Future<void> Function()? callback) => primary.onModelStart = callback;

  @override
  Future<ExtractedReceipt> extract(Uint8List image, {String? mime}) async {
    final a = await primary.extractWithText(image, mime: mime);
    final v = vlm;
    if (v == null) return a.receipt;
    final ExtractedReceipt b;
    try {
      b = await v.extract(image, mime: mime);
    } on AiException {
      return copyReceipt(
        a.receipt,
        lowConfidenceFields: [...a.receipt.lowConfidenceFields, 'vlm_unavailable'],
      );
    }
    return reconcileReadings(a.receipt, b, a.ocrText);
  }
}

/// Merges the OCR + text reading [a] with the vision reading [b] (see
/// [HybridExtractor]). Public for tests.
ExtractedReceipt reconcileReadings(
  ExtractedReceipt a,
  ExtractedReceipt b,
  String ocrText,
) {
  final seen = numberTokens(ocrText);
  final low = [...a.lowConfidenceFields];
  var total = a.total;
  if (a.total != null && b.total != null && cents(a.total!) != cents(b.total!)) {
    if (!seen.contains(cents(a.total!)) && seen.contains(cents(b.total!))) {
      total = b.total;
    }
    low.add('total');
  }
  if (a.lines.length != b.lines.length) {
    low.add('lines.count');
    return copyReceipt(a, total: total, lowConfidenceFields: low);
  }
  final lines = <ReceiptLine>[];
  for (var i = 0; i < a.lines.length; i++) {
    final x = a.lines[i];
    final y = b.lines[i].lineTotal;
    if (x.lineTotal != null && y != null && cents(x.lineTotal!) != cents(y)) {
      low.add('lines[$i].line_total');
      if (!seen.contains(cents(x.lineTotal!)) && seen.contains(cents(y))) {
        lines.add(copyLine(x, lineTotal: y));
        continue;
      }
    }
    lines.add(x);
  }
  return copyReceipt(a, lines: lines, total: total, lowConfidenceFields: low);
}

Future<ExtractedReceipt> _ask(
  LlmClient llm,
  List<LlmMessage> messages,
  AiCancelToken? cancel,
) async => sanitizeFlags(
  ExtractedReceipt.fromJson(
    await llm.chatJson(
      messages,
      schema: receiptJsonSchema,
      schemaName: 'extracted_receipt',
      cancel: cancel,
    ),
  ),
);

/// One repair attempt after the lines do not add up. Keeps the retry only when
/// it is closer to the total; otherwise keeps the original and flags the total.
Future<ExtractedReceipt> _retryOnce(
  LlmClient llm,
  List<LlmMessage> messages,
  ExtractedReceipt first,
  AiCancelToken? cancel, {
  String? ocrText,
}) async {
  double gap(ExtractedReceipt r) => ((linesSum(r) ?? 0) - (r.total ?? 0)).abs();
  ExtractedReceipt? second;
  try {
    second = repairArithmetic(
      await _ask(llm, [
        ...messages,
        LlmMessage.user(
          receiptRepairPrompt(
            previousJson: jsonEncode(first.toJson()),
            linesSum: linesSum(first) ?? 0,
            total: first.total ?? 0,
          ),
        ),
      ], cancel),
      ocrText: ocrText,
    );
  } on AiBadResponseException {
    second = null; // a bad retry must not lose the first reading
  }
  final best = second != null && second.total != null && gap(second) < gap(first)
      ? second
      : first;
  return sumMismatch(best)
      ? copyReceipt(best, lowConfidenceFields: [...best.lowConfidenceFields, 'total'])
      : best;
}
