import 'dart:convert';

import 'package:drift/drift.dart';

import '../data/database.dart';
import '../data/sync/sync_schema.dart';
import '../core/time_codec.dart';
import '../data/sync/sync_server.dart';
import '../domain/ai/chat_search.dart';
import 'ai_photo_store.dart';

/// The hub's answers to `/v1/ai/history` and `/v1/ai/blob`: the chat archive
/// from its database and the photo originals from its [AiPhotoStore].
class AiHubReads implements AiReadHandler {
  AiHubReads({required this.db, required this.photos});

  final AppDatabase db;
  final AiPhotoStore photos;

  /// A page of one thread's messages older than [before] (a `created_at`
  /// cursor; null = from the newest), as sync rows, oldest first within the
  /// page. [more] says there are older ones still.
  @override
  Future<Map<String, Object?>> history(
    String threadId,
    String? before,
    int limit,
  ) async {
    final cols = await syncedColumns(db, 'ai_messages');
    final rows = await db
        .customSelect(
          'SELECT ${cols.join(', ')} FROM ai_messages WHERE thread_id = ? '
          '${before == null ? '' : 'AND created_at < ? '}'
          'ORDER BY created_at DESC, id DESC LIMIT ?',
          variables: [
            Variable.withString(threadId),
            if (before != null) Variable.withString(before),
            Variable.withInt(limit + 1),
          ],
        )
        .get();
    final page = rows.take(limit).toList().reversed;
    return {
      'messages': [
        for (final r in page) {for (final c in cols) c: r.data[c]},
      ],
      'more': rows.length > limit,
    };
  }

  /// Messages matching [query] / [range] (the same rule as the device's own
  /// search, `searchChatDocs`), at most [limit], best first, as sync rows.
  /// Only messages created on or after the range's first day can match (a
  /// receipt is never sent before its own date); at most [scanCap] are read.
  @override
  Future<Map<String, Object?>> search(
    String query, {
    String? threadId,
    ChatDateRange range = const ChatDateRange(),
    int limit = 50,
  }) async {
    final cols = await syncedColumns(db, 'ai_messages');
    final from = range.fromUtc;
    final skipped = kChatSearchSkippedKinds.toList();
    final rows = await db
        .customSelect(
          'SELECT ${cols.join(', ')} FROM ai_messages '
          'WHERE kind NOT IN (${List.filled(skipped.length, '?').join(', ')}) '
          '${threadId == null ? '' : 'AND thread_id = ? '}'
          '${from == null ? '' : 'AND created_at >= ? '}'
          'ORDER BY created_at DESC, id DESC LIMIT ?',
          variables: [
            for (final k in skipped) Variable.withString(k),
            if (threadId != null) Variable.withString(threadId),
            if (from != null) Variable.withString(dateTimeToDb(from)!),
            Variable.withInt(scanCap),
          ],
        )
        .get();
    final byId = <String, Map<String, Object?>>{};
    final docs = <ChatSearchDoc>[];
    for (final r in rows) {
      final d = r.data;
      final doc = ChatSearchDoc.of(
        id: '${d['id']}',
        threadId: '${d['thread_id']}',
        kind: '${d['kind']}',
        body: '${d['body'] ?? ''}',
        contentJson: '${d['content_json'] ?? '{}'}',
        createdAt: '${d['created_at']}',
      );
      if (doc == null) continue;
      docs.add(doc);
      byId[doc.id] = {for (final c in cols) c: d[c]};
    }
    final hits = searchChatDocs(docs, query, range: range, limit: limit);
    return {
      'messages': [for (final h in hits) byId[h.id]],
      'truncated': rows.length >= scanCap,
    };
  }

  /// The most messages one search reads.
  static const scanCap = 20000;

  /// One photo, or `{error: not_found}`.
  @override
  Future<Map<String, Object?>> blob(String blobId) async {
    final p = await photos.read(blobId);
    if (p == null) return {'error': 'not_found'};
    return {'mime': p.mime, 'data': base64.encode(p.data)};
  }
}
