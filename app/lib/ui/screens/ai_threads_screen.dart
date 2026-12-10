import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../ai_history_loader.dart';
import '../ai_providers.dart';
import '../ai_ui_providers.dart';
import '../dialog_stack.dart';
import '../search_targets.dart';
import '../time_format.dart' show formatDateTime, wallFromUtc;
import '../../core/time_codec.dart';
import '../widgets/ai_chat_search.dart';
import '../widgets/app_toast.dart';
import '../widgets/glass.dart';
import 'ai_chat_screen.dart';
import 'settings_screen.dart';

/// The "connect a hub" state shown instead of the assistant on a device that is
/// not paired with a hub.
class AiHubRequired extends StatelessWidget {
  const AiHubRequired({super.key});

  @override
  Widget build(BuildContext context) => Center(
    key: const ValueKey('ai-hub-required'),
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.hub_outlined, size: 48),
          const SizedBox(height: 12),
          const Text(
            'Connect a hub in Settings to use the assistant',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          FilledButton(
            key: const ValueKey('ai-hub-required-settings'),
            onPressed: () => SettingsScreen.open(context),
            child: const Text('Open Settings'),
          ),
        ],
      ),
    ),
  );
}

/// The list of chats: open, create, rename, delete, and search them all
/// (this device's messages and the hub's archive).
class AiThreadsScreen extends ConsumerStatefulWidget {
  const AiThreadsScreen({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => const GlassPage(child: AiThreadsScreen()),
    ),
  );

  @override
  ConsumerState<AiThreadsScreen> createState() => _AiThreadsScreenState();
}

class _AiThreadsScreenState extends ConsumerState<AiThreadsScreen>
    with SearchTargetState<AiThreadsScreen> {
  // Made in initState (never lazily: dispose must not create it, ref is gone).
  late final AiChatSearchController _search;
  final _searchText = TextEditingController();
  final _searchFocus = FocusNode();
  bool _searchOpen = false;

  @override
  void initState() {
    super.initState();
    _search = AiChatSearchController(
      local: (q, r) => ref.read(aiChatServiceProvider).searchLocal(q, range: r),
      archive: ref.read(aiArchiveSearchProvider),
    );
    registerSearchTarget();
  }

  @override
  void dispose() {
    unregisterSearchTarget();
    _search.dispose();
    _searchText.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  void openSearch() {
    setState(() => _searchOpen = true);
    focusSearchField(_searchFocus, _searchText);
  }

  void _closeSearch() {
    _searchText.clear();
    _search.clear();
    setState(() => _searchOpen = false);
  }

  /// Opens the hit's chat at that message, with the same search in its bar.
  void _openHit(AiMessage hit) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => GlassPage(
          child: AiChatScreen(
            threadId: hit.threadId,
            focusMessage: hit,
            initialQuery: _search.query,
            initialRange: _search.range,
          ),
        ),
      ),
    );
  }

  Future<void> _newThread(BuildContext context, WidgetRef ref) async {
    final overlay = rootOverlayOf(context);
    final navigator = Navigator.of(context);
    try {
      final id = await ref.read(aiChatServiceProvider).createThread();
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => GlassPage(child: AiChatScreen(threadId: id)),
        ),
      );
    } catch (e) {
      showInfoToast(overlay, '$e');
    }
  }

  Future<void> _rename(BuildContext context, WidgetRef ref, AiThread t) async {
    final service = ref.read(aiChatServiceProvider);
    final c = TextEditingController(text: t.title);
    final title = await showStackedDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename chat'),
        content: TextField(
          key: const ValueKey('ai-thread-title'),
          controller: c,
          autofocus: true,
          onSubmitted: (v) => Navigator.of(ctx).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('ai-thread-title-save'),
            onPressed: () => Navigator.of(ctx).pop(c.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    c.dispose();
    if (title != null) await service.renameThread(t.id, title);
  }

  /// Asks, then deletes the chat for good (here and on the hub).
  Future<void> _delete(BuildContext context, WidgetRef ref, AiThread t) async {
    final service = ref.read(aiChatServiceProvider);
    final overlay = rootOverlayOf(context);
    final name = t.title.isEmpty ? 'New chat' : t.title;
    final ok = await showStackedDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete chat?'),
        content: Text(
          '«$name» with all its messages and photos will be deleted here and on '
          'the hub. Transactions it already added to the budget stay.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('ai-thread-delete-cancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('ai-thread-delete-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await service.deleteThread(t.id);
    } catch (e) {
      showInfoToast(overlay, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = ref.watch(aiHubReadyProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Assistant'),
        actions: [
          if (ready && !_searchOpen)
            IconButton(
              key: const ValueKey('ai-threads-search'),
              tooltip: 'Search chats',
              icon: const Icon(Icons.search),
              onPressed: openSearch,
            ),
        ],
      ),
      floatingActionButton: ready
          ? FloatingActionButton(
              key: const ValueKey('ai-new-thread'),
              heroTag: null,
              tooltip: 'New chat',
              onPressed: () => _newThread(context, ref),
              child: const Icon(Icons.add_comment_outlined),
            )
          : null,
      body: !ready
          ? const AiHubRequired()
          : Column(
              children: [
                if (_searchOpen) ...[
                  AiSearchBar(
                    controller: _search,
                    text: _searchText,
                    focusNode: _searchFocus,
                    onClose: _closeSearch,
                  ),
                  AiSearchStatus(controller: _search),
                ],
                Expanded(child: _body()),
              ],
            ),
    );
  }

  Widget _body() {
    return ListenableBuilder(
      listenable: _search,
      builder: (context, _) {
        final threads = ref.watch(aiThreadsProvider);
        if (_searchOpen && _search.active) {
          return AiSearchResults(
            controller: _search,
            threadTitles: {
              for (final t in threads.asData?.value ?? const <AiThread>[]) t.id: t.title,
            },
            onOpen: _openHit,
          );
        }
        return threads.when(
                  loading: () => const SizedBox.shrink(),
                  error: (e, _) => Center(child: Text('$e')),
                  data: (threads) => threads.isEmpty
                      ? const Center(
                          key: ValueKey('ai-threads-empty'),
                          child: Text('No chats yet. Tap + to start one.'),
                        )
                      : ListView.builder(
                          key: const ValueKey('ai-threads-list'),
                          itemCount: threads.length,
                          itemBuilder: (_, i) {
                            final t = threads[i];
                            return ListTile(
                              key: ValueKey('ai-thread-${t.id}'),
                              title: Text(t.title.isEmpty ? 'New chat' : t.title),
                              subtitle: Text(
                                formatDateTime(wallFromUtc(dateTimeFromDb(t.updatedAt)!)),
                              ),
                              onTap: () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      GlassPage(child: AiChatScreen(threadId: t.id)),
                                ),
                              ),
                              trailing: PopupMenuButton<String>(
                                key: ValueKey('ai-thread-menu-${t.id}'),
                                onSelected: (v) {
                                  if (v == 'rename') _rename(context, ref, t);
                                  if (v == 'delete') _delete(context, ref, t);
                                },
                                itemBuilder: (ctx) => [
                                  const PopupMenuItem(
                                    value: 'rename',
                                    child: Text('Rename'),
                                  ),
                                  PopupMenuItem(
                                    key: ValueKey('ai-thread-delete-${t.id}'),
                                    value: 'delete',
                                    child: Text(
                                      'Delete',
                                      style: TextStyle(
                                        color: Theme.of(ctx).colorScheme.error,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                );
      },
    );
  }
}
