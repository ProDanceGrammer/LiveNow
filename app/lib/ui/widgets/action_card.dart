import 'action_name_text.dart';
import '../shortcut_keys.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/queries.dart';
import '../current_icons.dart';
import '../current_selection.dart';
import '../edit_action.dart';
import '../layout.dart';
import '../providers.dart';
import '../urgency_colors.dart';
import '../undo.dart';
import 'glass.dart';
import '../time_format.dart';
import 'action_tile.dart'
    show formatActionDuration, formatUrgency, iconForAction;
import 'action_time_label.dart';
import 'direction_badge.dart';
import 'hover_toolbar.dart';
import 'param_icons.dart';
import 'quick_action_bar.dart';
import 'quick_action_list.dart';
import 'round_check.dart';

/// One card on the Current Actions board: name, its current time range
/// (`start_at` -> `end_at` — kept in sync with the real started/finished
/// time by Start/Finish, so there's a single time to show and to postpone,
/// not a separate "scheduled" one). The quick-action buttons live in a hover
/// toolbar ([HoverToolbarHost]) that exists only while the mouse rests on the
/// card — a board of cards must not carry a button row each. Tapping anywhere
/// on the card opens the full editor; tapping the time specifically opens a
/// quick date/time picker instead.
class ActionCard extends ConsumerWidget {
  final ActionListItem action;

  const ActionCard({super.key, required this.action});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The minute tick only re-evaluates the end side; the check itself uses the
    // current moment, so a Start just pressed shows as running at once (the
    // pinned board time can be up to a minute older than the new start).
    ref.watch(currentBoardNowProvider);
    final isRunning = action.isRunningAt(DateTime.now().toUtc());
    final urgency = ref.watch(
      actionUrgencyProvider.select((m) => m[action.id]),
    );
    // The direction badges can be switched off for the whole board; then the
    // icons source is not even subscribed to.
    final icons = ref.watch(currentIconsProvider)
        ? ref.watch(actionDirectionIconsProvider.select((m) => m[action.id]))
        : null;
    final timeLine = _formatTimeLine(action);
    final selected = ref.watch(
      currentSelectionProvider.select((s) => s.contains(action.id)),
    );
    final primary = Theme.of(context).colorScheme.primary;
    final isDone = action.isDoneAt(ref.watch(currentBoardNowProvider));
    // Urgency tint like the calendar: running cards get none, unlinked ones
    // are white; done cards get the same band, muted.
    final dark = Theme.of(context).brightness == Brightness.dark;
    // No growth direction: white, "fill me in".
    final unlinked = ref.watch(
      actionsWithDirectionsProvider.select(
        (s) => s != null && !s.contains(action.id),
      ),
    );
    final tint = isRunning
        ? null
        : unlinked
        ? emptyColors(dark: dark, done: isDone)
        : urgency != null
        ? (isDone
              ? urgencyColorsMuted(urgency, dark: dark)
              : urgencyColors(urgency, dark: dark))
        : null;
    final fg = tint?.fg;
    final nameStyle = Theme.of(context).textTheme.titleSmall?.copyWith(
      color: fg,
      decoration: action.isAllDay && isDone ? TextDecoration.lineThrough : null,
    );

    final card = GestureDetector(
      onSecondaryTapDown: (d) =>
          _showContextMenu(context, ref, d.globalPosition),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: HoverToolbarHost(
          toolbarBuilder: (_) => HoverToolbarPill(
            child: QuickActionBar(
              actionId: action.id,
              onDelete: () => _deleteFromToolbar(context, ref),
              tileSize: 28,
              iconSize: 18,
              spacing: 2,
            ),
          ),
          child: GlassSurface(
            radius: 20,
            // Cards sit directly on the page background: a slightly stronger
            // fill and the cheap soft shadow rings give them clear edges against
            // the clouds. No blurred window (invisible at this size, costs ms).
            strength: 1.25,
            // Not on a phone: the rings spill past the card edges there.
            shadow: !usePhoneLayout(context),
            blurWindow: false,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => _onTap(context, ref),
                // Phone: long-press opens the action list (Start, Finish,
                // Postpone ..., Select, Delete); once cards are selected it
                // toggles this one like a tap.
                onLongPress: usePhoneLayout(context)
                    ? () => _onLongPress(context, ref)
                    : null,
                // A Container without a decoration is just the padding; a
                // selected card adds a 2 px primary border and a faint fill.
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: (selected || tint != null)
                      ? BoxDecoration(
                          color: selected
                              ? Color.alphaBlend(
                                  primary.withValues(alpha: 0.12),
                                  tint?.bg ?? const Color(0x00000000),
                                )
                              : tint!.bg,
                          borderRadius: BorderRadius.circular(20),
                          border: selected
                              ? Border.all(color: primary, width: 2)
                              : null,
                        )
                      : null,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          if (action.isAllDay)
                            SizedBox(
                              width: 24,
                              height: 24,
                              child: RoundCheck(
                                key: const ValueKey('allDayCheckbox'),
                                value: isDone,
                                size: 16,
                                hit: 24,
                                color:
                                    fg ??
                                    Theme.of(context).colorScheme.onSurface,
                                checkColor:
                                    tint?.bg ??
                                    Theme.of(context).colorScheme.surface,
                                onTap: () => runUndoableToggleDone(
                                  context,
                                  ref,
                                  action.id,
                                ),
                              ),
                            )
                          else
                            Icon(
                              iconForAction(action, isRunning),
                              size: 20,
                              color: isRunning
                                  ? Theme.of(context).colorScheme.primary
                                  : fg,
                            ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: ActionNameText(action.name, style: nameStyle),
                          ),
                          if (urgency != null)
                            Padding(
                              padding: const EdgeInsets.only(left: 8),
                              child: ParamValue.urgency(
                                formatUrgency(urgency),
                                key: const ValueKey('actionUrgencyChip'),
                                size: 19,
                                style: Theme.of(context).textTheme.labelSmall,
                                color:
                                    fg ??
                                    Theme.of(context).colorScheme.onSurface,
                                // On a tinted card the icon follows the text
                                // colour (the violet token is for neutral
                                // surfaces).
                                iconColor: fg,
                              ),
                            ),
                        ],
                      ),
                      if (timeLine != null ||
                          (icons != null && icons.isNotEmpty))
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Row(
                            children: [
                              // Takes the width the badge leaves and wraps onto
                              // a second line instead of overflowing.
                              Expanded(
                                child: timeLine == null
                                    ? const SizedBox.shrink()
                                    : Padding(
                                        padding: const EdgeInsets.only(
                                          left: 28,
                                        ),
                                        child: Align(
                                          alignment: Alignment.centerLeft,
                                          child: ActionTimeLabel(
                                            action: action,
                                            text: timeLine,
                                            style: fg == null
                                                ? null
                                                : TextStyle(color: fg),
                                          ),
                                        ),
                                      ),
                              ),
                              if (icons != null && icons.isNotEmpty)
                                DirectionBadge(
                                  key: const ValueKey('actionCardIcons'),
                                  actionId: action.id,
                                  icons: icons,
                                  maxCount: 4,
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (!usePhoneLayout(context)) return card;
    return _swipeable(context, ref, card);
  }

  /// Phone: swipe right = Start, swipe left = Finish - always, whatever the
  /// action's state; a swipe never deletes. Both go through the undoable helpers;
  /// the card itself never leaves by the swipe (`confirmDismiss` returns false): the list updates from the data.
  Widget _swipeable(
    BuildContext context,
    WidgetRef ref,
    Widget card,
  ) {
    Widget bg(Color color, IconData icon, String label, Alignment align) =>
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(20),
          ),
          alignment: align,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: Colors.white),
              const SizedBox(width: 6),
              Text(label, style: const TextStyle(color: Colors.white)),
            ],
          ),
        );
    return Dismissible(
      key: ValueKey('swipe-${action.id}'),
      direction: DismissDirection.horizontal,
      // Swiping right is always Start, swiping left always Finish (whatever the
      // action's state).
      background: bg(
        Colors.blue.shade700,
        Icons.play_arrow_rounded,
        'Start',
        Alignment.centerLeft,
      ),
      secondaryBackground: bg(
        Colors.green.shade700,
        Icons.check_rounded,
        'Finish',
        Alignment.centerRight,
      ),
      confirmDismiss: (direction) async {
        final service = ref.read(actionServiceProvider);
        if (direction == DismissDirection.endToStart) {
          runUndoable(
            context,
            ref,
            action.id,
            'Finished',
            () => service.finish(action.id),
          );
        } else {
          runUndoable(
            context,
            ref,
            action.id,
            'Started',
            () => service.start(action.id),
          );
        }
        return false;
      },
      child: card,
    );
  }

  /// The toolbar's Delete: the whole selection when this card is part of a
  /// multi-selection, else just this card.
  void _deleteFromToolbar(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(currentSelectionProvider.notifier);
    final selection = notifier.state;
    if (selection.length > 1 && selection.contains(action.id)) {
      final ids = selection.toList();
      notifier.state = const {};
      runUndoableDeleteMany(context, ref, ids);
    } else {
      runUndoableDelete(context, ref, action.id);
    }
  }

  void _onLongPress(BuildContext context, WidgetRef ref) {
    if (ref.read(currentSelectionProvider).isNotEmpty) {
      _toggleSelected(ref);
      return;
    }
    showQuickActionSheet(
      context,
      ref,
      actionId: action.id,
      title: action.name,
      onSelect: () => ref.read(currentSelectionProvider.notifier).state = {
        action.id,
      },
      onDelete: () => runUndoableDelete(context, ref, action.id),
    );
  }

  void _toggleSelected(WidgetRef ref) {
    final notifier = ref.read(currentSelectionProvider.notifier);
    final next = <String>{...notifier.state};
    if (!next.remove(action.id)) next.add(action.id);
    notifier.state = next;
  }

  /// Ctrl/Shift+click toggles this card in the selection (no editor); a
  /// plain click resets the selection and opens the editor.
  void _onTap(BuildContext context, WidgetRef ref) {
    final keys = HardwareKeyboard.instance;
    final notifier = ref.read(currentSelectionProvider.notifier);
    // On a phone, once something is selected a tap just toggles (no keys).
    if (isPrimaryPressed() ||
        keys.isShiftPressed ||
        (usePhoneLayout(context) && notifier.state.isNotEmpty)) {
      _toggleSelected(ref);
      return;
    }
    if (notifier.state.isNotEmpty) notifier.state = const {};
    openActionEditor(context, ref, action.id);
  }

  /// Right-click menu: a red "Delete" (undoable afterwards) that deletes the
  /// whole selection when this card is part of one.
  Future<void> _showContextMenu(
    BuildContext context,
    WidgetRef ref,
    Offset position,
  ) async {
    final selectionNotifier = ref.read(currentSelectionProvider.notifier);
    if (!selectionNotifier.state.contains(action.id)) {
      selectionNotifier.state = {action.id};
    }
    final ids = selectionNotifier.state.toList();
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(position.dx, position.dy, 0, 0),
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(
          value: 'delete',
          child: Text(
            ids.length > 1 ? 'Delete ${ids.length} actions' : 'Delete',
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      ],
    );
    if (choice == 'delete' && context.mounted) {
      selectionNotifier.state = const {};
      if (ids.length > 1) {
        await runUndoableDeleteMany(context, ref, ids);
      } else {
        await runUndoableDelete(context, ref, action.id);
      }
    }
  }

  /// Independently shows a date on the start and/or the end whenever that
  /// side isn't today — showing it only when start/end differ *from each
  /// other* (the old behaviour) meant a range entirely in the past could
  /// render with no date at all, which is exactly the confusing case.
  /// Appends the computed duration (see `computeActionDuration`) — and, if
  /// there's no schedule at all yet, shows just the duration on its own
  /// rather than hiding it entirely, so it's still visible/tappable-to-edit.
  String? _formatTimeLine(ActionListItem a) {
    if (a.startAt == null) {
      return a.isAllDay ? null : formatActionDuration(a);
    }
    final range = formatTimeRange(a.startAt, a.endAt, isAllDay: a.isAllDay)!;
    return a.isAllDay ? range : '$range · ${formatActionDuration(a)}';
  }
}
