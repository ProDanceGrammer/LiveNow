import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database.dart';
import '../domain/ai/ai_batch_service.dart';
import '../domain/ai/ai_chat_service.dart';
import '../domain/ai/ai_protocol.dart' show AddedLine, LineEdit;
import '../domain/ai/ai_settings_store.dart';
import 'providers.dart';

final aiChatServiceProvider = Provider<AiChatService>(
  (ref) => AiChatService(ref.watch(databaseProvider)),
);

final aiBatchServiceProvider = Provider<AiBatchService>(
  (ref) => AiBatchService(ref.watch(databaseProvider)),
);

final aiSettingsStoreProvider = Provider<AiSettingsStore>(
  (ref) => AiSettingsStore(ref.watch(databaseProvider)),
);

/// Chats, most recently active first (archived ones are hidden).
final aiThreadsProvider = StreamProvider.autoDispose<List<AiThread>>(
  (ref) => ref.watch(aiChatServiceProvider).watchThreads(),
);

/// The newest messages of a thread, oldest first. Older ones are fetched with
/// `AiChatService.olderMessages`.
final aiMessagesProvider = StreamProvider.autoDispose
    .family<List<AiMessage>, String>(
      (ref, threadId) =>
          ref.watch(aiChatServiceProvider).watchMessages(threadId),
    );

/// The action a draft card names, live (null while it does not exist here).
final aiDraftActionProvider = StreamProvider.autoDispose.family<ActionRow?, String>(
  (ref, id) {
    final db = ref.watch(databaseProvider);
    return (db.select(db.actionsTable)..where((t) => t.id.equals(id))).watchSingleOrNull();
  },
);

final aiJobProvider = StreamProvider.autoDispose.family<AiJob?, String>(
  (ref, jobId) => ref.watch(aiChatServiceProvider).watchJob(jobId),
);

/// Jobs of a thread that are being worked on or wait for the user.
final aiLiveJobsProvider = StreamProvider.autoDispose.family<List<AiJob>, String>(
  (ref, threadId) => ref.watch(aiChatServiceProvider).watchLiveJobs(threadId),
);

/// The status row of a job (read by job: it sits where the job first began).
final aiJobStatusProvider = StreamProvider.autoDispose.family<AiMessage?, String>(
  (ref, jobId) => ref.watch(aiChatServiceProvider).watchStatusOf(jobId),
);

/// The newest answer the user wrote in a thread (to a question or a draft).
final aiLastAnswerProvider = StreamProvider.autoDispose.family<AiMessage?, String>(
  (ref, threadId) => ref.watch(aiChatServiceProvider).watchLastAnswer(threadId),
);

/// The user's unsent edits of one draft: per line index, and the label of a
/// chosen / newly created category.
class AiDraftEditsState {
  const AiDraftEditsState({
    this.edits = const {},
    this.categoryNames = const {},
    this.added = const [],
    this.addedCategoryNames = const [],
  });

  final Map<int, LineEdit> edits;
  final Map<int, String> categoryNames;

  /// Lines the user added by hand, and the label of each one's category
  /// (parallel lists).
  final List<AddedLine> added;
  final List<String?> addedCategoryNames;
}

/// Edits live HERE, keyed by the draft message id (not in the card's State), so
/// a rebuilt, reordered or scrolled-away card never loses them. Cleared after
/// Confirm / Reject.
class AiDraftEditsNotifier extends Notifier<AiDraftEditsState> {
  AiDraftEditsNotifier(this.messageId);

  final String messageId;

  @override
  AiDraftEditsState build() => const AiDraftEditsState();

  /// Sets the given edits and category labels in one state change.
  void apply({
    Map<int, LineEdit> edits = const {},
    Map<int, String> categoryNames = const {},
  }) {
    state = AiDraftEditsState(
      edits: {...state.edits, ...edits},
      categoryNames: {...state.categoryNames, ...categoryNames},
      added: state.added,
      addedCategoryNames: state.addedCategoryNames,
    );
  }

  /// Replaces the edit of line [index]; null removes it.
  void setEdit(int index, LineEdit? edit) {
    final edits = {...state.edits};
    if (edit == null) {
      edits.remove(index);
    } else {
      edits[index] = edit;
    }
    state = AiDraftEditsState(
      edits: edits,
      categoryNames: state.categoryNames,
      added: state.added,
      addedCategoryNames: state.addedCategoryNames,
    );
  }

  void addLine(AddedLine line, String? categoryName) {
    state = AiDraftEditsState(
      edits: state.edits,
      categoryNames: state.categoryNames,
      added: [...state.added, line],
      addedCategoryNames: [...state.addedCategoryNames, categoryName],
    );
  }

  void removeAdded(int n) {
    if (n < 0 || n >= state.added.length) return;
    state = AiDraftEditsState(
      edits: state.edits,
      categoryNames: state.categoryNames,
      added: [...state.added]..removeAt(n),
      addedCategoryNames: [...state.addedCategoryNames]..removeAt(n),
    );
  }

  void clear() => state = const AiDraftEditsState();
}

final aiDraftEditsProvider =
    NotifierProvider.family<AiDraftEditsNotifier, AiDraftEditsState, String>(
      AiDraftEditsNotifier.new,
    );
