/// Search in the assistant's chats: one rule for the device's own messages and
/// for the hub's archive (`/v1/ai/search` runs the same code), so both find the
/// same things. Pure: it reads `AiMessage` rows given to it, never the database.
library;

import 'dart:convert';

import '../../core/local_time.dart';
import '../search_match.dart';
import '../../data/database.dart' show AiMessage;
import 'ai_protocol.dart';

/// Kinds that are never search hits: progress lines, button taps, retries.
const kChatSearchSkippedKinds = {
  AiMessageKind.status,
  AiMessageKind.confirm,
  AiMessageKind.retry,
};

/// A day range in the app time zone: [fromUtc] is local midnight of the first
/// day, [toUtc] local midnight AFTER the last day (exclusive). Either may be open.
class ChatDateRange {
  const ChatDateRange({this.fromUtc, this.toUtc});

  final DateTime? fromUtc;
  final DateTime? toUtc;

  bool get isOpen => fromUtc == null && toUtc == null;

  bool contains(DateTime utc) =>
      (fromUtc == null || !utc.isBefore(fromUtc!)) &&
      (toUtc == null || utc.isBefore(toUtc!));

  Map<String, Object?> toJson() => {
    if (fromUtc != null) 'from': fromUtc!.toUtc().toIso8601String(),
    if (toUtc != null) 'to': toUtc!.toUtc().toIso8601String(),
  };

  static ChatDateRange fromJson(Map<String, Object?> j) => ChatDateRange(
    fromUtc: j['from'] is String ? DateTime.tryParse(j['from']! as String)?.toUtc() : null,
    toUtc: j['to'] is String ? DateTime.tryParse(j['to']! as String)?.toUtc() : null,
  );

  /// The whole local days [firstDay]..[lastDay] (UTC instants inside them).
  static ChatDateRange days(DateTime? firstDay, DateTime? lastDay) => ChatDateRange(
    fromUtc: firstDay == null ? null : localDayStart(firstDay.toUtc()),
    toUtc: lastDay == null ? null : calendarAddDays(localDayStart(lastDay.toUtc()), 1),
  );
}

/// What a message is searched by: its text, then what its card shows.
class ChatSearchDoc {
  ChatSearchDoc({
    required this.id,
    required this.threadId,
    required this.kind,
    required this.createdAt,
    required this.text,
    this.receiptAt,
  });

  final String id;
  final String threadId;
  final String kind;

  /// The message's own time (UTC).
  final DateTime createdAt;

  /// The searchable text: the body first, then the card's strings and amounts.
  final String text;

  /// The receipt's date on a draft / result (UTC), else null.
  final DateTime? receiptAt;

  /// From an `ai_messages` row's columns. Null for a skipped kind or a row
  /// without a readable time.
  static ChatSearchDoc? of({
    required String id,
    required String threadId,
    required String kind,
    required String body,
    required String contentJson,
    required String createdAt,
  }) {
    if (kChatSearchSkippedKinds.contains(kind)) return null;
    final at = DateTime.tryParse(createdAt)?.toUtc();
    if (at == null) return null;
    Object? content;
    try {
      content = jsonDecode(contentJson);
    } catch (_) {
      content = null;
    }
    final parts = <String>[if (body.trim().isNotEmpty) body.trim()];
    DateTime? receiptAt;
    if (content is Map) {
      _collect(content, parts);
      final a = content['at'];
      if (a is String) receiptAt = DateTime.tryParse(a)?.toUtc();
    }
    return ChatSearchDoc(
      id: id,
      threadId: threadId,
      kind: kind,
      createdAt: at,
      text: parts.join('\n'),
      receiptAt: receiptAt,
    );
  }

  /// In [range] by its own day or by its receipt's day.
  bool inRange(ChatDateRange range) =>
      range.isOpen ||
      range.contains(createdAt) ||
      (receiptAt != null && range.contains(receiptAt!));
}

/// JSON keys whose values are bookkeeping, ids or offered choices (not what
/// the card says), or the raw OCR reading (`source`) and an earlier saved copy
/// (`seen`): searching them would find nearly everything.
const _skipKeys = {
  'v', 'id', 'i', 'at', 'source', 'seen', 'overrides', 'handled', 'applied',
  'blockers', 'flags', 'candidates', 'options', 'option_ids', 'answer_id',
  'fx_source', 'job_kind', 'match_kind', 'unit', 'currency', 'started',
  'step', 'pct_from', 'pct_to', 'estimate_ms', 'remaining_ms', 'step_index',
  'step_count', 'confidence', 'difference', 'recommended', 'retryable',
  'blob_ids', 'kind',
};

/// Number keys worth finding by their value (prices and totals).
const _amountKeys = {'amount', 'unit_price', 'price', 'quantity', 'lines_sum', 'expected'};

void _collect(Object? node, List<String> out, [String? key]) {
  if (key != null && (_skipKeys.contains(key) || key.endsWith('_id'))) return;
  if (node is String) {
    final s = node.trim();
    if (s.isNotEmpty) out.add(s);
  } else if (node is num) {
    if (key != null && _amountKeys.contains(key) && node.isFinite) {
      out.add(_amount(node));
    }
  } else if (node is Map) {
    for (final e in node.entries) {
      _collect(e.value, out, e.key.toString());
    }
  } else if (node is List) {
    for (final e in node) {
      _collect(e, out, key);
    }
  }
}

/// `111.79`, `145` (no `.00`), as the cards print them.
String _amount(num v) {
  final s = v.toStringAsFixed(2);
  return s.endsWith('.00') ? s.substring(0, s.length - 3) : s;
}

/// The docs matching [query] and [range]: whole-word hits first, then the
/// others, NEWEST first inside each group. An empty query with a date range
/// lists everything in the range; empty both = nothing.
List<ChatSearchDoc> searchChatDocs(
  Iterable<ChatSearchDoc> docs,
  String query, {
  ChatDateRange range = const ChatDateRange(),
  int? limit,
}) {
  final q = foldSearch(query);
  if (q.isEmpty && range.isOpen) return const [];
  final inRange = [
    for (final d in docs)
      if (d.inRange(range)) d,
  ]..sort((a, b) {
      final c = b.createdAt.compareTo(a.createdAt);
      return c != 0 ? c : b.id.compareTo(a.id);
    });
  final ranked = q.isEmpty ? inRange : rankMatches(inRange, query, (d) => [d.text]);
  return limit == null || ranked.length <= limit ? ranked : ranked.sublist(0, limit);
}

/// A short piece of [text] around the first match of [query] (whole text up to
/// [width] when there is no query or no match), on one line.
String chatSnippet(String text, String query, {int width = 90}) {
  final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  final q = foldSearch(query);
  if (q.isEmpty) return _cut(flat, 0, width);
  // Positions come from a plain lower-cased copy (same length as [flat]); a
  // match only foldSearch sees (Turkish İ/ı) shows the start instead.
  final pos = flat.toLowerCase().indexOf(q);
  if (pos < 0) return _cut(flat, 0, width);
  final start = (pos - width ~/ 3).clamp(0, flat.length);
  return _cut(flat, start, width);
}

String _cut(String s, int start, int width) {
  final end = (start + width).clamp(0, s.length);
  return '${start > 0 ? '…' : ''}${s.substring(start, end)}${end < s.length ? '…' : ''}';
}

/// [messages] (any mix: this device's and the hub's, duplicates allowed)
/// ranked by [searchChatDocs], each message once.
List<AiMessage> mergeChatHits(
  Iterable<AiMessage> messages,
  String query, {
  ChatDateRange range = const ChatDateRange(),
  int? limit,
}) {
  final byId = <String, AiMessage>{};
  final docs = <ChatSearchDoc>[];
  for (final m in messages) {
    if (byId.containsKey(m.id)) continue;
    final doc = chatSearchDocOf(m);
    if (doc == null) continue;
    byId[m.id] = m;
    docs.add(doc);
  }
  return [
    for (final d in searchChatDocs(docs, query, range: range, limit: limit)) byId[d.id]!,
  ];
}

/// The search doc of an `ai_messages` row.
ChatSearchDoc? chatSearchDocOf(AiMessage m) => ChatSearchDoc.of(
  id: m.id,
  threadId: m.threadId,
  kind: m.kind,
  body: m.body,
  contentJson: m.contentJson,
  createdAt: m.createdAt,
);
