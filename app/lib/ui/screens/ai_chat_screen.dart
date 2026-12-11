import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform_info.dart';
import '../../data/database.dart';
import '../../domain/ai/ai_chat_service.dart';
import '../../domain/ai/ai_draft.dart';
import '../../domain/ai/ai_protocol.dart';
import '../../domain/ai/chat_search.dart';
import '../../domain/ai/photo_prep.dart';
import '../ai_history_loader.dart';
import '../ai_providers.dart';
import '../ai_ui_providers.dart';
import '../search_targets.dart';
import '../shortcut_keys.dart';
import '../widgets/ai_chat_search.dart';
import '../widgets/ai_draft_card.dart';
import '../widgets/ai_message_widgets.dart';
import '../widgets/ai_progress_bar.dart';
import '../widgets/ai_question_card.dart';
import '../widgets/ai_result_card.dart';
import '../widgets/app_toast.dart';
import 'ai_threads_screen.dart' show AiHubRequired;

/// One conversation with the assistant.
class AiChatScreen extends ConsumerStatefulWidget {
  const AiChatScreen({
    super.key,
    required this.threadId,
    this.initialFile,
    this.initialPhotos = const [],
    this.focusMessage,
    this.initialQuery = '',
    this.initialRange = const ChatDateRange(),
  });

  final String threadId;

  /// A search hit to scroll to and highlight on open (from the chat list's
  /// search), with the search that found it ([initialQuery], [initialRange]).
  final AiMessage? focusMessage;
  final String initialQuery;
  final ChatDateRange initialRange;

  /// A statement file that opened this chat (shared from another app): it
  /// waits in the composer like a picked one.
  final StatementPick? initialFile;

  /// Pictures shared from another app: attached to the composer on open
  /// (resized like picked photos), never sent without Send.
  final List<Uint8List> initialPhotos;

  @override
  ConsumerState<AiChatScreen> createState() => _AiChatScreenState();
}

class _AiChatScreenState extends ConsumerState<AiChatScreen>
    with SearchTargetState<AiChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
  bool _sending = false;

  /// Photos picked but not sent yet: they go out with the next Send, together
  /// with the typed text, as ONE message.
  final List<PreparedPhoto> _pending = [];

  /// A statement file picked or pasted but not sent yet (only one). It goes
  /// out as its own message after the photos.
  StatementPick? _file;

  /// Messages loaded by "load older" (oldest first), kept outside the stream.
  List<AiMessage> _older = const [];
  bool _loadingOlder = false;
  bool _noMoreOlder = false;

  // ---- search in this chat ---------------------------------------------------

  // Made in initState (never lazily: dispose must not create it, ref is gone).
  late final AiChatSearchController _search;
  final _searchText = TextEditingController();
  final _searchFocus = FocusNode();
  bool _searchOpen = false;

  /// The hits in chat order, NEWEST first (index 0 = the newest hit).
  List<AiMessage> _hits = const [];
  int _hitIndex = -1;

  /// Where each built message is (for the jump) and the one lit up now.
  final Map<String, BuildContext> _anchors = {};
  String? _highlightId;
  Timer? _highlightTimer;
  int _jumpGeneration = 0;

  /// The hit this screen was opened at: the first result list selects it
  /// instead of jumping to the newest hit.
  String? _pendingFocusId;

  @override
  void openSearch() {
    setState(() => _searchOpen = true);
    focusSearchField(_searchFocus, _searchText);
  }

  void _closeSearch() {
    _searchText.clear();
    _search.clear();
    setState(() {
      _searchOpen = false;
      _hits = const [];
      _hitIndex = -1;
    });
  }

  void _onSearchResults() {
    if (!mounted) return;
    final hits = [..._search.results]..sort((a, b) {
        final c = b.createdAt.compareTo(a.createdAt);
        return c != 0 ? c : b.id.compareTo(a.id);
      });
    final selected = _hitIndex >= 0 && _hitIndex < _hits.length ? _hits[_hitIndex].id : null;
    final current = selected ?? _pendingFocusId;
    if (current != null && hits.any((h) => h.id == current)) _pendingFocusId = null;
    setState(() {
      _hits = hits;
      final keep = current == null ? -1 : hits.indexWhere((h) => h.id == current);
      _hitIndex = keep >= 0 ? keep : (hits.isEmpty ? -1 : 0);
    });
    // A fresh result list jumps to its newest hit (a kept one stays put).
    if (current == null && _hitIndex >= 0) unawaited(_jumpTo(_hits[_hitIndex]));
  }

  /// [older] = true goes to the next OLDER hit.
  void _stepHit(bool older) {
    if (_hits.isEmpty) return;
    final n = _hits.length;
    final i = older ? (_hitIndex + 1) % n : (_hitIndex - 1 + n) % n;
    setState(() => _hitIndex = i);
    unawaited(_jumpTo(_hits[i]));
  }

  /// Brings [hit] into the list (older pages from this device, then the hub),
  /// scrolls it to the middle of the view and lights it up for a moment.
  Future<void> _jumpTo(AiMessage hit) async {
    final gen = ++_jumpGeneration;
    bool loaded() => _shown(
          ref.read(aiMessagesProvider(widget.threadId)).asData?.value ?? const [],
        ).any((m) => m.id == hit.id);
    for (var tries = 0; !loaded() && !_noMoreOlder && tries < 60; tries++) {
      if (_loadingOlder) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      } else {
        await _loadOlder();
      }
      if (!mounted || gen != _jumpGeneration) return;
    }
    if (!loaded()) {
      // Not reachable page by page (the hub is away): show it on its own.
      setState(() => _older = [..._older, hit]);
    }
    if (!mounted || gen != _jumpGeneration) return;
    setState(() => _highlightId = hit.id);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) setState(() => _highlightId = null);
    });
    // The list is lazy: walk from the newest end towards older messages until
    // the hit is built, then centre it.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || gen != _jumpGeneration || !_scroll.hasClients) return;
    if (_anchors[hit.id] == null) _scroll.jumpTo(0);
    for (var step = 0; step < 400; step++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || gen != _jumpGeneration || !_scroll.hasClients) return;
      final ctx = _anchors[hit.id];
      if (ctx != null && ctx.mounted) {
        await Scrollable.ensureVisible(
          ctx,
          alignment: 0.5,
          duration: const Duration(milliseconds: 250),
        );
        return;
      }
      final pos = _scroll.position;
      if (pos.pixels >= pos.maxScrollExtent) return;
      _scroll.jumpTo(
        (pos.pixels + pos.viewportDimension * 0.8).clamp(0.0, pos.maxScrollExtent),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _search = AiChatSearchController(
      local: (q, r) => ref
          .read(aiChatServiceProvider)
          .searchLocal(q, threadId: widget.threadId, range: r),
      archive: ref.read(aiArchiveSearchProvider),
      threadId: widget.threadId,
    )..addListener(_onSearchResults);
    registerSearchTarget();
    final focus = widget.focusMessage;
    if (focus != null || widget.initialQuery.isNotEmpty || !widget.initialRange.isOpen) {
      _searchOpen = true;
      _pendingFocusId = focus?.id;
      _searchText.text = widget.initialQuery;
      _search
        ..query = widget.initialQuery
        ..range = widget.initialRange;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (focus != null) unawaited(_jumpTo(focus));
        if (_search.active) unawaited(_search.run());
      });
    }
    _file = widget.initialFile;
    if (widget.initialPhotos.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _addPhotos(() async => widget.initialPhotos);
      });
    }
    _scroll.addListener(() {
      if (_scroll.hasClients &&
          _scroll.position.pixels >= _scroll.position.maxScrollExtent - 80) {
        _loadOlder();
      }
    });
  }

  @override
  void dispose() {
    unregisterSearchTarget();
    _highlightTimer?.cancel();
    _search
      ..removeListener(_onSearchResults)
      ..dispose();
    _searchText.dispose();
    _searchFocus.dispose();
    _input.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Sends the pending photos and the typed text as one message (a text with
  /// no photo is an ordinary text message).
  Future<void> _send() async {
    final text = _input.text;
    if ((text.trim().isEmpty && _pending.isEmpty && _file == null) ||
        _sending) {
      return;
    }
    final overlay = rootOverlayOf(context);
    final service = ref.read(aiChatServiceProvider);
    final photos = List<PreparedPhoto>.of(_pending);
    final file = _file;
    setState(() => _sending = true);
    try {
      if (photos.isNotEmpty) {
        // Photos first (with the text), then the statement on its own.
        await service.sendPhotos(widget.threadId, photos, caption: text);
        _input.clear();
        _pending.clear();
        if (file != null) {
          await service.sendStatement(
            widget.threadId,
            fileName: file.name,
            bytes: file.bytes,
          );
          _file = null;
        }
      } else if (file != null) {
        await service.sendStatement(
          widget.threadId,
          fileName: file.name,
          bytes: file.bytes,
          caption: text,
        );
        _input.clear();
        _file = null;
      } else {
        await service.sendText(widget.threadId, text);
        _input.clear();
      }
    } catch (e) {
      showInfoToast(overlay, '$e');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// Picks one or more photos and keeps them in the composer until Send.
  Future<void> _attach(AiPhotoSource source) async {
    final pick = ref.read(aiPhotoPickerProvider);
    await _addPhotos(() => pick(source));
  }

  /// Pastes an image from the clipboard (desktop Ctrl/Cmd+V, the "Paste photo"
  /// menu item, an Android keyboard insert); the same path and limits as
  /// picking. With no image on the clipboard desktop Ctrl+V pastes text.
  Future<void> _pasteImage() async {
    final clip = ref.read(aiClipboardPhotosProvider);
    await _addPhotos(clip.read);
  }

  Future<void> _ctrlV() async {
    final clip = ref.read(aiClipboardPhotosProvider);
    final editable = _focus.context?.findAncestorStateOfType<EditableTextState>();
    var photos = const <Uint8List>[];
    try {
      photos = await clip.read();
    } catch (_) {}
    if (!mounted) return;
    if (photos.isNotEmpty) {
      await _addPhotos(() async => photos);
      return;
    }
    // No image: a statement file, else plain text.
    StatementPick? file;
    try {
      file = await ref.read(aiClipboardStatementProvider).read();
    } catch (_) {}
    if (!mounted) return;
    if (file == null) {
      editable?.pasteText(SelectionChangedCause.keyboard);
    } else {
      _setFile(file);
    }
  }

  /// Picks one statement file (CSV / XLSX / XLS); it waits until Send.
  Future<void> _attachStatement() async {
    if (_sending) return;
    final overlay = rootOverlayOf(context);
    final pick = ref.read(aiStatementPickerProvider);
    try {
      final file = await pick();
      if (file != null && mounted) _setFile(file);
    } on FormatException catch (e) {
      showInfoToast(overlay, e.message);
    } catch (e) {
      showInfoToast(overlay, '$e');
    }
  }

  Future<void> _pasteStatement() async {
    final overlay = rootOverlayOf(context);
    try {
      final file = await ref.read(aiClipboardStatementProvider).read();
      if (file != null && mounted) _setFile(file);
    } on FormatException catch (e) {
      showInfoToast(overlay, e.message);
    } catch (e) {
      showInfoToast(overlay, '$e');
    }
  }

  /// Takes [file] as the pending one (a new file replaces the old one) after
  /// the same checks Send makes, so a bad file is refused right away.
  void _setFile(StatementPick file) {
    final overlay = rootOverlayOf(context);
    if (file.bytes.isEmpty) {
      showInfoToast(overlay, 'The file is empty.');
    } else if (file.bytes.length > AiChatService.maxStatementBytes) {
      showInfoToast(overlay, 'The file is too large (more than 5 MB).');
    } else if (AiChatService.statementMime(file.name, file.bytes) == null) {
      showInfoToast(
        overlay,
        'Only CSV, XLSX or XLS statement files can be sent.',
      );
    } else {
      setState(() => _file = file);
    }
  }

  Future<void> _addPhotos(Future<List<Uint8List>> Function() get) async {
    if (_sending) return;
    final overlay = rootOverlayOf(context);
    final prep = ref.read(aiPhotoPrepProvider);
    setState(() => _sending = true);
    try {
      final picked = await get();
      final room = AiChatService.maxPhotosPerMessage - _pending.length;
      final added = <PreparedPhoto>[
        for (final bytes in picked.take(room)) await prep(bytes),
      ];
      if (picked.length > room && mounted) {
        showInfoToast(
          overlay,
          'Only ${AiChatService.maxPhotosPerMessage} photos fit in one message',
        );
      }
      if (mounted) setState(() => _pending.addAll(added));
    } on FormatException catch (e) {
      showInfoToast(overlay, e.message);
    } catch (e) {
      showInfoToast(overlay, '$e');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _loadOlder() async {
    if (_loadingOlder || _noMoreOlder) return;
    final shown = _shown(
      ref.read(aiMessagesProvider(widget.threadId)).asData?.value ?? const [],
    );
    if (shown.isEmpty) return;
    _loadingOlder = true;
    final service = ref.read(aiChatServiceProvider);
    final hub = ref.read(aiHistoryLoaderProvider);
    try {
      final before = shown.first.createdAt;
      var page = await service.olderMessages(widget.threadId, before);
      if (page.isEmpty) page = await hub(widget.threadId, before);
      if (!mounted) return;
      setState(() {
        if (page.isEmpty) {
          _noMoreOlder = true;
        } else {
          _older = [...page, ..._older];
        }
      });
    } catch (_) {
      // Leave the button so the user can try again.
    } finally {
      _loadingOlder = false;
    }
  }

  /// Older + newest, oldest first, without duplicates.
  List<AiMessage> _shown(List<AiMessage> window) {
    final seen = <String>{};
    final all = [..._older, ...window]
      ..sort((a, b) {
        final c = a.createdAt.compareTo(b.createdAt);
        return c != 0 ? c : a.id.compareTo(b.id);
      });
    return [
      for (final m in all)
        if (seen.add(m.id)) m,
    ];
  }

  Future<void> _retry(AiMessage error) async {
    final jobId = error.jobId;
    if (jobId == null) return;
    final overlay = rootOverlayOf(context);
    final service = ref.read(aiChatServiceProvider);
    try {
      await service.retryJob(jobId);
    } catch (e) {
      showInfoToast(overlay, '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = ref.watch(aiHubReadyProvider);
    final waiting =
        ready &&
        ref.watch(aiHubUnreachableProvider) &&
        (ref.watch(aiQueuedJobCountProvider).asData?.value ?? 0) > 0;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Assistant chat'),
        actions: [
          if (ready && !_searchOpen)
            IconButton(
              key: const ValueKey('ai-chat-search'),
              tooltip: 'Search in this chat',
              icon: const Icon(Icons.search),
              onPressed: openSearch,
            ),
        ],
      ),
      body: !ready
          ? const AiHubRequired()
          : Column(
              children: [
                if (waiting)
                  Container(
                    key: const ValueKey('ai-waiting-for-hub'),
                    width: double.infinity,
                    color: Theme.of(context).colorScheme.tertiaryContainer,
                    padding: const EdgeInsets.all(6),
                    child: const Text(
                      'Waiting for hub - your messages will be sent when it is reachable',
                      textAlign: TextAlign.center,
                    ),
                  ),
                if (_searchOpen) ...[
                  AiSearchBar(
                    controller: _search,
                    text: _searchText,
                    focusNode: _searchFocus,
                    hint: 'Search in this chat',
                    onClose: _closeSearch,
                    // Enter goes to the next older hit, like the arrow.
                    onSubmitted: (_) => _stepHit(true),
                    trailing: [
                      Text(
                        _hits.isEmpty ? '0/0' : '${_hitIndex + 1}/${_hits.length}',
                        key: const ValueKey('ai-search-count'),
                      ),
                      IconButton(
                        key: const ValueKey('ai-search-prev'),
                        tooltip: 'Older match',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.keyboard_arrow_up),
                        onPressed: _hits.isEmpty ? null : () => _stepHit(true),
                      ),
                      IconButton(
                        key: const ValueKey('ai-search-next'),
                        tooltip: 'Newer match',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.keyboard_arrow_down),
                        onPressed: _hits.isEmpty ? null : () => _stepHit(false),
                      ),
                    ],
                  ),
                  AiSearchStatus(controller: _search),
                ],
                Expanded(child: _messages()),
                AiProgressBar(threadId: widget.threadId),
                _inputArea(context),
              ],
            ),
    );
  }

  Widget _messages() {
    final async = ref.watch(aiMessagesProvider(widget.threadId));
    return async.when(
      loading: () => const SizedBox.shrink(),
      error: (e, _) => Center(child: Text('$e')),
      data: (window) {
        final items = _shown(window);
        if (items.isEmpty) {
          return const Center(
            key: ValueKey('ai-chat-empty'),
            child: Text('Send a receipt photo or a note to start.'),
          );
        }
        final decisions = <String, ConfirmDecision>{};
        // The newest Retry the user sent per job: an error card older than it
        // was already retried (the hub removes it once the job is requeued).
        final retriedAt = <String, String>{};
        // The Confirm row behind each decision (draft id -> row id).
        final decisionRow = <String, String>{};
        for (final m in items) {
          if (m.kind == AiMessageKind.confirm) {
            final d = ConfirmDecision.fromJson(aiContent(m));
            decisions[d.draftMessageId] = d;
            decisionRow[d.draftMessageId] = m.id;
          } else if (m.kind == AiMessageKind.retry && m.jobId != null) {
            retriedAt[m.jobId!] = m.createdAt;
          }
        }
        // A Confirm the hub saw but could not write (the sum did not match)
        // is no decision: the draft offers Confirm / Reject again.
        for (final m in items) {
          final row = decisionRow[m.id];
          if (m.kind != AiMessageKind.draft || row == null) continue;
          if (decisions[m.id]!.confirm &&
              DraftCard.fromJson(aiContent(m)).confirmBlocked(row)) {
            decisions.remove(m.id);
          }
        }
        bool canRetry(AiMessage error) {
          if (aiContent(error)['retryable'] != true) return false;
          final at = retriedAt[error.jobId];
          return at == null || at.compareTo(error.createdAt) < 0;
        }
        String? lastOf(String kind) {
          for (var i = items.length - 1; i >= 0; i--) {
            if (items[i].kind == kind) return items[i].id;
          }
          return null;
        }

        final lastStatus = lastOf(AiMessageKind.status);
        // The newest draft that still waits for the user carries the plain keys.
        String? lastPendingDraft;
        for (var i = items.length - 1; i >= 0; i--) {
          if (items[i].kind == AiMessageKind.draft &&
              !decisions.containsKey(items[i].id)) {
            lastPendingDraft = items[i].id;
            break;
          }
        }
        // The newest draft of the job a question belongs to: its lines are what
        // the question is about (price, quantity, offered categories).
        DraftCard? draftOf(AiMessage q) {
          final job = q.jobId;
          if (job == null) return null;
          for (var j = items.length - 1; j >= 0; j--) {
            if (items[j].kind == AiMessageKind.draft && items[j].jobId == job) {
              return DraftCard.fromJson(aiContent(items[j]));
            }
          }
          return null;
        }

        final lastQuestion = lastOf(AiMessageKind.question);
        final lastResult = lastOf(AiMessageKind.result);
        final hasOlderButton = !_noMoreOlder;
        final count = items.length + (hasOlderButton ? 1 : 0);
        final indexById = {
          for (var i = 0; i < items.length; i++) 'ai-msg-${items[i].id}': i,
        };
        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: ListView.builder(
              key: const ValueKey('ai-chat-list'),
              controller: _scroll,
              reverse: true,
              itemCount: count,
              // A new message must not move the State of the cards above it
              // (their edits, scroll positions): items are found by key.
              findChildIndexCallback: (key) {
                if (key is! ValueKey<String>) return null;
                final id = key.value;
                if (!id.startsWith('ai-msg-')) return null;
                final i = indexById[id];
                return i == null ? null : items.length - 1 - i;
              },
              itemBuilder: (_, r) {
                // reverse: index 0 is the newest.
                final i = items.length - 1 - r;
                if (i < 0) {
                  return Center(
                    child: TextButton(
                      key: const ValueKey('ai-load-older'),
                      onPressed: _loadOlder,
                      child: const Text('Load older messages'),
                    ),
                  );
                }
                final m = items[i];
                return KeyedSubtree(
                  key: ValueKey('ai-msg-${m.id}'),
                  child: _MessageAnchor(
                    id: m.id,
                    anchors: _anchors,
                    highlighted: m.id == _highlightId,
                    child: switch (m.kind) {
                    AiMessageKind.photo => AiPhotoBubble(message: m),
                    AiMessageKind.status => AiStatusLine(
                      message: m,
                      latest: m.id == lastStatus,
                    ),
                    AiMessageKind.draft => AiDraftCard(
                      message: m,
                      decision: decisions[m.id],
                      latest: m.id == lastPendingDraft,
                    ),
                    AiMessageKind.question => AiQuestionCard(
                      message: m,
                      latest: m.id == lastQuestion,
                      draft: draftOf(m),
                    ),
                    AiMessageKind.result => AiResultCard(
                      message: m,
                      latest: m.id == lastResult,
                    ),
                    AiMessageKind.confirm => AiDecisionBubble(message: m),
                    AiMessageKind.error => AiErrorCard(
                      message: m,
                      onRetry: canRetry(m) ? () => _retry(m) : null,
                    ),
                    _ => AiTextBubble(message: m),
                  },
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }

  /// The default text menu plus "Paste photo" while the clipboard holds an image
/// (every copied photo is pasted).
  Widget _contextMenu(BuildContext context, EditableTextState state) {
    final clip = ref.read(aiClipboardPhotosProvider);
    final fileClip = ref.read(aiClipboardStatementProvider);
    return FutureBuilder<List<bool>>(
      future: Future.wait([
        clip.has().then<bool>((b) => b, onError: (_) => false),
        fileClip.has().then<bool>((b) => b, onError: (_) => false),
      ]),
      builder: (context, snap) {
        final items = [...state.contextMenuButtonItems];
        if (snap.data?[1] == true) {
          items.add(
            ContextMenuButtonItem(
              label: 'Paste file',
              onPressed: () {
                state.hideToolbar();
                _pasteStatement();
              },
            ),
          );
        }
        if (snap.data?[0] == true) {
          items.add(
            ContextMenuButtonItem(
              label: 'Paste photo',
              onPressed: () {
                state.hideToolbar();
                _pasteImage();
              },
            ),
          );
        }
        return AdaptiveTextSelectionToolbar.buttonItems(
          anchors: state.contextMenuAnchors,
          buttonItems: items,
        );
      },
    );
  }

  Widget _inputArea(BuildContext context) {
    return SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_file != null) _pendingFile(_file!),
                if (_pending.isNotEmpty) _pendingStrip(),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    _attachButton(),
                    Expanded(
                      child: Focus(
                        // Enter sends, Shift+Enter inserts a new line.
                        onKeyEvent: (node, e) {
                          if (e is KeyDownEvent &&
                              (e.logicalKey == LogicalKeyboardKey.enter ||
                                  e.logicalKey ==
                                      LogicalKeyboardKey.numpadEnter) &&
                              !HardwareKeyboard.instance.isShiftPressed) {
                            _send();
                            return KeyEventResult.handled;
                          }
                          if (e is KeyDownEvent &&
                              isDesktopPlatform &&
                              primaryActivator(
                                LogicalKeyboardKey.keyV,
                              ).accepts(e, HardwareKeyboard.instance)) {
                            _ctrlV();
                            return KeyEventResult.handled;
                          }
                          return KeyEventResult.ignored;
                        },
                        child: TextField(
                          key: const ValueKey('ai-chat-input'),
                          controller: _input,
                          focusNode: _focus,
                          minLines: 1,
                          maxLines: 6,
                          keyboardType: TextInputType.multiline,
                          contextMenuBuilder: _contextMenu,
                          contentInsertionConfiguration:
                              defaultTargetPlatform == TargetPlatform.android
                              ? ContentInsertionConfiguration(
                                  allowedMimeTypes: const [
                                    'image/png',
                                    'image/jpeg',
                                    'image/webp',
                                    'image/gif',
                                  ],
                                  onContentInserted: (c) {
                                    final data = c.data;
                                    if (c.hasData && data != null) {
                                      _addPhotos(
                                        () async => [Uint8List.fromList(data)],
                                      );
                                    }
                                  },
                                )
                              : null,
                          decoration: const InputDecoration(
                            hintText: 'Message, or paste a checklist',
                            isDense: true,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('ai-chat-send'),
                      tooltip: 'Send',
                      onPressed: _sending ? null : _send,
                      icon: const Icon(Icons.send),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The photos waiting for Send, each with a small remove button.
  Widget _pendingStrip() {
    return SizedBox(
      height: 68,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(vertical: 4),
        itemCount: _pending.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (_, i) => Stack(
          clipBehavior: Clip.none,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.memory(
                _pending[i].bytes,
                key: ValueKey('ai-chat-pending-$i'),
                width: 60,
                height: 60,
                cacheWidth: 120,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => const SizedBox(
                  width: 60,
                  height: 60,
                  child: Icon(Icons.broken_image_outlined),
                ),
              ),
            ),
            Positioned(
              top: -6,
              right: -6,
              child: InkWell(
                key: ValueKey('ai-chat-pending-remove-$i'),
                onTap: _sending ? null : () => setState(() => _pending.removeAt(i)),
                child: const CircleAvatar(
                  radius: 10,
                  child: Icon(Icons.close, size: 12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The statement file waiting for Send, as a chip with a remove button.
  Widget _pendingFile(StatementPick file) {
    final sheet = !file.name.toLowerCase().endsWith('.csv');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: InputChip(
        key: const ValueKey('ai-chat-pending-file-0'),
        avatar: Icon(
          sheet ? Icons.table_chart_outlined : Icons.description_outlined,
          size: 18,
        ),
        label: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 280),
          child: Text(file.name, overflow: TextOverflow.ellipsis),
        ),
        deleteIcon: const Icon(
          Icons.close,
          size: 16,
          key: ValueKey('ai-chat-pending-file-remove-0'),
        ),
        onDeleted: _sending ? null : () => setState(() => _file = null),
      ),
    );
  }

  Widget _attachButton() {
    if (aiHasCamera) {
      return PopupMenuButton<String>(
        key: const ValueKey('ai-chat-attach'),
        icon: const Icon(Icons.add_a_photo_outlined),
        tooltip: 'Attach a photo or a statement file',
        enabled: !_sending,
        onSelected: (v) {
          if (v == 'statement') {
            _attachStatement();
          } else {
            _attach(
              v == 'camera' ? AiPhotoSource.camera : AiPhotoSource.gallery,
            );
          }
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'camera', child: Text('Take a photo')),
          PopupMenuItem(value: 'gallery', child: Text('From gallery')),
          PopupMenuItem(
            key: ValueKey('ai-chat-attach-statement'),
            value: 'statement',
            child: Text('Statement file (CSV/XLSX)'),
          ),
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          key: const ValueKey('ai-chat-attach'),
          tooltip: 'Attach an image file',
          onPressed: _sending ? null : () => _attach(AiPhotoSource.file),
          icon: const Icon(Icons.attach_file),
        ),
        IconButton(
          key: const ValueKey('ai-chat-attach-statement'),
          tooltip: 'Statement file (CSV/XLSX)',
          onPressed: _sending ? null : _attachStatement,
          icon: const Icon(Icons.table_chart_outlined),
        ),
      ],
    );
  }
}

/// Always around a message (so the card below never changes place in the
/// tree): records where the message is built, for the search's jump, and
/// lights it up while it is the hit just jumped to.
class _MessageAnchor extends StatefulWidget {
  const _MessageAnchor({
    required this.id,
    required this.anchors,
    required this.highlighted,
    required this.child,
  });

  final String id;
  final Map<String, BuildContext> anchors;
  final bool highlighted;
  final Widget child;

  @override
  State<_MessageAnchor> createState() => _MessageAnchorState();
}

class _MessageAnchorState extends State<_MessageAnchor> {
  @override
  void initState() {
    super.initState();
    widget.anchors[widget.id] = context;
  }

  @override
  void didUpdateWidget(_MessageAnchor old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id && identical(old.anchors[old.id], context)) {
      old.anchors.remove(old.id);
    }
    widget.anchors[widget.id] = context;
  }

  @override
  void dispose() {
    if (identical(widget.anchors[widget.id], context)) widget.anchors.remove(widget.id);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // No key here: a changing key would rebuild the card (losing its edits).
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      decoration: BoxDecoration(
        color: widget.highlighted ? cs.primary.withValues(alpha: 0.14) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
      ),
      child: widget.child,
    );
  }
}
