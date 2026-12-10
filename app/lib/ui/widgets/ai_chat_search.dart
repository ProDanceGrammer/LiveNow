import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/database.dart';
import '../../domain/ai/ai_protocol.dart';
import '../../domain/ai/chat_search.dart';
import '../../domain/search_match.dart';
import '../ai_history_loader.dart' show AiArchiveSearch;
import '../time_format.dart';
import '../../core/time_codec.dart';

/// The state of one chat search (the chat list's, over all chats, or one
/// chat's): the query and the date filter, the hits from this device at once
/// and the hub's archive hits merged in when they arrive.
class AiChatSearchController extends ChangeNotifier {
  AiChatSearchController({required this.local, required this.archive, this.threadId});

  /// This device's search (`AiChatService.searchLocal`).
  final Future<List<AiMessage>> Function(String query, ChatDateRange range) local;
  final AiArchiveSearch archive;

  /// One chat, or null for all chats.
  final String? threadId;

  String query = '';
  ChatDateRange range = const ChatDateRange();

  /// Best first (whole-word hits, newest first inside a group).
  List<AiMessage> results = const [];
  bool searchingArchive = false;

  /// The last search could not reach the hub's archive: only this device's
  /// messages were searched.
  bool archiveUnavailable = false;

  /// A search has finished at least once for the current query and filter.
  bool done = false;

  Timer? _debounce;
  int _generation = 0;
  bool _disposed = false;

  bool get active => foldSearch(query).isNotEmpty || !range.isOpen;

  void setQuery(String q) {
    if (q == query) return;
    query = q;
    _schedule(const Duration(milliseconds: 350));
  }

  void setRange(ChatDateRange r) {
    range = r;
    _schedule(Duration.zero);
  }

  void clear() {
    query = '';
    range = const ChatDateRange();
    _schedule(Duration.zero);
  }

  void _schedule(Duration wait) {
    _debounce?.cancel();
    done = false;
    if (!active) {
      _generation++;
      results = const [];
      searchingArchive = false;
      archiveUnavailable = false;
      notifyListeners();
      return;
    }
    notifyListeners();
    _debounce = Timer(wait, run);
  }

  /// Searches now: this device first, then the hub's archive.
  Future<void> run() async {
    final gen = ++_generation;
    final q = query;
    final r = range;
    final mine = await local(q, r);
    if (_disposed || gen != _generation) return;
    results = mine;
    searchingArchive = true;
    notifyListeners();
    List<AiMessage>? far;
    try {
      far = await archive(q, threadId: threadId, range: r);
    } on Object {
      far = null;
    }
    if (_disposed || gen != _generation) return;
    searchingArchive = false;
    archiveUnavailable = far == null;
    done = true;
    if (far != null) results = mergeChatHits([...mine, ...far], q, range: r);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    super.dispose();
  }
}

/// `9 Nov 2026 – 12 Nov 2026` (one day: just that day).
String chatRangeLabel(ChatDateRange r) {
  String day(DateTime utc) => formatDate(wallFromUtc(utc));
  final from = r.fromUtc;
  // toUtc is the midnight after the last day: show the day before it.
  final last = r.toUtc?.subtract(const Duration(hours: 12));
  if (from != null && last != null) {
    final a = day(from);
    final b = day(last);
    return a == b ? a : '$a – $b';
  }
  if (from != null) return 'from ${day(from)}';
  if (last != null) return 'until ${day(last)}';
  return 'Dates';
}

/// Asks for a day range (app time zone) and sets it on [controller].
Future<void> pickChatRange(BuildContext context, AiChatSearchController controller) async {
  final now = wallFromUtc(DateTime.now().toUtc());
  DateTime wallDay(DateTime utc) {
    final w = wallFromUtc(utc);
    return DateTime(w.year, w.month, w.day);
  }

  final r = controller.range;
  final picked = await showDateRangePicker(
    context: context,
    firstDate: DateTime(now.year - 10),
    lastDate: DateTime(now.year + 1, 12, 31),
    initialDateRange: r.fromUtc == null || r.toUtc == null
        ? null
        : DateTimeRange(
            start: wallDay(r.fromUtc!),
            end: wallDay(r.toUtc!.subtract(const Duration(hours: 12))),
          ),
  );
  if (picked == null) return;
  // Noon of each picked day in the app zone: never the neighbouring day.
  DateTime noon(DateTime d) => utcFromWall(DateTime.utc(d.year, d.month, d.day, 12));
  controller.setRange(ChatDateRange.days(noon(picked.start), noon(picked.end)));
}

/// The search row: field, date filter, [trailing] (the chat's counter and
/// arrows) and close.
class AiSearchBar extends StatelessWidget {
  const AiSearchBar({
    super.key,
    required this.controller,
    required this.text,
    required this.focusNode,
    required this.onClose,
    this.hint = 'Search chats',
    this.trailing = const [],
    this.onSubmitted,
  });

  final AiChatSearchController controller;
  final TextEditingController text;
  final FocusNode focusNode;
  final VoidCallback onClose;
  final String hint;
  final List<Widget> trailing;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => LayoutBuilder(
        builder: (context, box) {
          // A phone: the date filter is an icon and the chosen range a line
          // of its own, so the field keeps its room.
          final narrow = box.maxWidth < 600;
          final hasRange = !controller.range.isOpen;
          final label = chatRangeLabel(controller.range);
          final clearRange = IconButton(
            key: const ValueKey('ai-search-dates-clear'),
            tooltip: 'Any date',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close, size: 16),
            onPressed: () => controller.setRange(const ChatDateRange()),
          );
          final row = Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('ai-search-field'),
                  controller: text,
                  focusNode: focusNode,
                  decoration: InputDecoration(
                    hintText: hint,
                    isDense: true,
                    prefixIcon: const Icon(Icons.search, size: 20),
                  ),
                  onChanged: controller.setQuery,
                  onSubmitted: onSubmitted,
                ),
              ),
              const SizedBox(width: 4),
              if (narrow)
                IconButton(
                  key: const ValueKey('ai-search-dates'),
                  tooltip: hasRange ? label : 'Filter by dates',
                  visualDensity: VisualDensity.compact,
                  isSelected: hasRange,
                  icon: const Icon(Icons.date_range),
                  onPressed: () => pickChatRange(context, controller),
                )
              else ...[
                TextButton.icon(
                  key: const ValueKey('ai-search-dates'),
                  onPressed: () => pickChatRange(context, controller),
                  icon: const Icon(Icons.date_range, size: 18),
                  label: Text(label),
                ),
                if (hasRange) clearRange,
              ],
              ...trailing,
              IconButton(
                key: const ValueKey('ai-search-close'),
                tooltip: 'Close search',
                visualDensity: narrow ? VisualDensity.compact : null,
                icon: const Icon(Icons.close),
                onPressed: onClose,
              ),
            ],
          );
          return Padding(
            key: const ValueKey('ai-search-bar'),
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
            child: !(narrow && hasRange)
                ? row
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      row,
                      Row(
                        children: [
                          const Icon(Icons.date_range, size: 16),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              label,
                              key: const ValueKey('ai-search-range-label'),
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                          clearRange,
                        ],
                      ),
                    ],
                  ),
          );
        },
      ),
    );
  }
}

/// One line under the bar: searching, how many, or that the hub's archive
/// was not searched.
class AiSearchStatus extends StatelessWidget {
  const AiSearchStatus({super.key, required this.controller});

  final AiChatSearchController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (!controller.active) return const SizedBox.shrink();
        final n = controller.results.length;
        final text = [
          if (controller.searchingArchive)
            'Searching the hub archive…'
          else if (controller.done)
            n == 0 ? 'Nothing found' : '$n found',
          if (controller.archiveUnavailable) 'hub archive not reachable: this device only',
        ].join(' · ');
        if (text.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Text(
            text,
            key: const ValueKey('ai-search-status'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        );
      },
    );
  }
}

IconData _kindIcon(String kind) => switch (kind) {
  AiMessageKind.photo => Icons.photo_outlined,
  AiMessageKind.draft => Icons.receipt_long_outlined,
  AiMessageKind.question => Icons.help_outline,
  AiMessageKind.result => Icons.check_circle_outline,
  AiMessageKind.error => Icons.error_outline,
  _ => Icons.chat_bubble_outline,
};

/// The chat list's results over all chats: chat, date, a piece of the text
/// around the match. [onOpen] opens the chat at that message.
class AiSearchResults extends StatelessWidget {
  const AiSearchResults({
    super.key,
    required this.controller,
    required this.threadTitles,
    required this.onOpen,
  });

  final AiChatSearchController controller;

  /// Chat id -> its title ('' = untitled).
  final Map<String, String> threadTitles;
  final void Function(AiMessage hit) onOpen;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final hits = controller.results;
        return ListView.builder(
          key: const ValueKey('ai-search-results'),
          itemCount: hits.length,
          itemBuilder: (context, i) {
            final m = hits[i];
            final title = threadTitles[m.threadId];
            final at = dateTimeFromDb(m.createdAt);
            final doc = chatSearchDocOf(m);
            return ListTile(
              key: ValueKey('ai-search-hit-${m.id}'),
              leading: Icon(_kindIcon(m.kind)),
              title: Text(
                [
                  (title == null || title.isEmpty) ? 'Chat' : title,
                  if (at != null) formatDateTime(wallFromUtc(at)),
                ].join(' · '),
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                doc == null ? m.body : chatSnippet(doc.text, controller.query),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => onOpen(m),
            );
          },
        );
      },
    );
  }
}
