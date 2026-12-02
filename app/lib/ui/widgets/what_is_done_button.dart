import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../core/settings.dart';
import '../../core/time_codec.dart';
import '../../data/database.dart';
import '../../domain/dependency_service.dart';
import '../../domain/diary_transfer.dart';
import '../dialog_stack.dart';
import '../providers.dart';
import '../undo.dart';
import '../work_hours.dart';
import 'app_toast.dart';
import 'notes_editor.dart';

/// The "What is done?" control in an action's Notes toolbar: a small "Blocks"
/// field (codes found in action names, e.g. `KBT, Target:Jeremy`; empty = every
/// tagged action) and the button that
///  - finds the tagged actions that touch the span from the end of the previous
///    same action (same name and Blocks) to this one's start (no previous:
///    the previous working day),
///  - appends them to the Notes as a "What is done?" checklist grouped by tag,
///  - and makes every one of them a Previous action of this action.
/// The codes are saved on the action (`result_note`, a column nothing else uses).
class WhatIsDoneControl extends ConsumerStatefulWidget {
  const WhatIsDoneControl({
    super.key,
    required this.actionId,
    required this.notesKey,
    this.initialBlocks,
    this.afterIcon,
  });

  final String actionId;
  final GlobalKey<NotesEditorState> notesKey;

  /// Shown right after the button (the Notes editor's expand toggle).
  final Widget? afterIcon;

  /// The saved codes. When the parent passes a NEW value (the row was changed
  /// elsewhere, e.g. by another dialog of the same action) the field follows it,
  /// unless the user has typed something of their own.
  final String? initialBlocks;

  @override
  ConsumerState<WhatIsDoneControl> createState() => WhatIsDoneControlState();
}

class WhatIsDoneControlState extends ConsumerState<WhatIsDoneControl> {
  late final TextEditingController _blocks = TextEditingController(
    text: widget.initialBlocks ?? '',
  );

  /// What the database holds, as far as this control knows (trimmed).
  late String _saved;

  @override
  void initState() {
    super.initState();
    _saved = (widget.initialBlocks ?? '').trim();
  }

  /// True when the field holds codes that are not written yet.
  bool get isDirty => _blocks.text.trim() != _saved;

  @override
  void didUpdateWidget(WhatIsDoneControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = (widget.initialBlocks ?? '').trim();
    if (next == (oldWidget.initialBlocks ?? '').trim()) return;
    // Untouched field: show the new value; a typed one is kept.
    if (!isDirty && _blocks.text != next) _blocks.text = next;
    _saved = next;
  }

  @override
  void dispose() {
    _blocks.dispose();
    super.dispose();
  }

  /// Writes the codes when they changed (also part of the action form's Save).
  Future<void> saveBlocks() => isDirty ? _saveBlocks() : Future.value();

  Future<void> _saveBlocks() {
    final db = ref.read(databaseProvider);
    final text = _blocks.text.trim();
    _saved = text;
    return (db.update(
      db.actionsTable,
    )..where((t) => t.id.equals(widget.actionId))).write(
      ActionsTableCompanion(resultNote: Value(text.isEmpty ? null : text)),
    );
  }

  Future<void> _run() async {
    // Everything that needs `context`/`ref` is read before the first await.
    final overlay = rootOverlayOf(context);
    final db = ref.read(databaseProvider);
    final deps = ref.read(dependencyServiceProvider);
    final history = ref.read(undoHistoryProvider.notifier);
    final weekdays = ref.read(workHoursProvider).workingWeekdays;
    final notes = widget.notesKey.currentState;
    final codes = parseBlockCodes(_blocks.text);
    final location = tz.getLocation(AppSettings.timeZoneName);
    if (notes == null) return;

    // The open editor's typed name (and the rest of its form) first, so the
    // action's own key below uses the CURRENT name; `self` is read after.
    await saveOpenEditorBeforeOpening();
    await _saveBlocks();
    final self = await (db.select(
      db.actionsTable,
    )..where((t) => t.id.equals(widget.actionId))).getSingleOrNull();
    if (self == null) return;
    final selfStart = dateTimeFromDb(self.startAt);
    final nowUtc = DateTime.now().toUtc();
    final windowEndForQuery = (selfStart ?? nowUtc).toUtc();
    final selfKey = sameDiaryKey(self.name, _blocks.text);

    // The previous same action: the latest timed action started before this
    // one with the same name and Blocks. Only the few small columns the key
    // needs are read, newest first, and the scan stops at the first match (an
    // older one still counts: the window is then capped).
    final earlier = await db
        .customSelect(
          'SELECT name, start_at, end_at, estimated_minutes, result_note '
          'FROM actions WHERE is_all_day = 0 AND id <> ? AND start_at < ? '
          'ORDER BY start_at DESC',
          variables: [
            Variable.withString(widget.actionId),
            Variable.withString(dateTimeToDb(windowEndForQuery)!),
          ],
          readsFrom: {db.actionsTable},
        )
        .get();
    DiaryPrevious? previous;
    for (final r in earlier) {
      if (sameDiaryKey(r.read<String>('name'), r.readNullable<String>('result_note')) !=
          selfKey) {
        continue;
      }
      previous = DiaryPrevious(
        startAt: dateTimeFromDb(r.read<String>('start_at'))!,
        endAt: dateTimeFromDb(r.readNullable<String>('end_at')),
        legacyMinutes: r.readNullable<int>('estimated_minutes'),
      );
      break;
    }
    final window = diaryWindow(
      selfStart: selfStart,
      now: nowUtc,
      previous: previous,
      weekdays: weekdays,
      location: location,
    );
    if (window == null) {
      showInfoToast(overlay, 'Pick at least one working day in Settings.');
      return;
    }

    final rows =
        await (db.select(db.actionsTable)..where(
              (t) =>
                  t.id.isNotValue(widget.actionId) &
                  t.startAt.isSmallerThanValue(dateTimeToDb(window.endUtc)!) &
                  // A long action ends inside the window; an all-day one (or
                  // one without an end) may start up to a day before it.
                  (t.endAt.isBiggerThanValue(dateTimeToDb(window.startUtc)!) |
                      t.startAt.isBiggerOrEqualValue(
                        dateTimeToDb(
                          window.startUtc.subtract(const Duration(days: 2)),
                        )!,
                      )),
            ))
            .get();
    final candidates = <DiaryAction>[
      for (final r in rows)
        if (sameDiaryKey(r.name, r.resultNote) != selfKey &&
            touchesWindow(
              startAt: dateTimeFromDb(r.startAt),
              endAt: dateTimeFromDb(r.endAt),
              isAllDay: r.isAllDay,
              legacyMinutes: r.estimatedMinutes,
              windowStart: window.startUtc,
              windowEnd: window.endUtc,
              location: location,
            ))
          DiaryAction(
            id: r.id,
            name: r.name,
            startAt: dateTimeFromDb(r.startAt)!,
          ),
    ];
    final diary = buildDiary(candidates, codes);
    final String label;
    if (window.fromPrevious) {
      label = diaryWindowLabel(window.startUtc, window.endUtc, location);
    } else {
      final day = tz.TZDateTime.from(window.startUtc, location);
      label = 'on ${day.day}.${day.month}.${day.year}';
    }
    if (diary.isEmpty) {
      showInfoToast(
        overlay,
        codes.isEmpty
            ? 'No tagged actions $label.'
            : 'No actions with these blocks $label.',
      );
      return;
    }

    await notes.appendChecklistSection('What is done?', [
      for (final g in diary.groups) (g.tag, [for (final i in g.items) i.text]),
    ]);

    // Previous actions: only the links that are new can be undone.
    final existing = {
      for (final d in await (db.select(
        db.actionDependenciesTable,
      )..where((t) => t.successorId.equals(widget.actionId))).get())
        d.predecessorId,
    };
    final added = <String>[];
    for (final id in diary.matchedIds) {
      if (existing.contains(id)) continue;
      try {
        await deps.addDependency(
          predecessorId: id,
          successorId: widget.actionId,
        );
        added.add(id);
      } on DependencyCycleException {
        // Would close a loop: that action simply is not linked.
      }
    }

    offerUndo(overlay, history, 'Added "What is done?" $label', () async {
      notes.undoLastEdit();
      for (final id in added) {
        await deps.removeDependency(
          predecessorId: id,
          successorId: widget.actionId,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const ValueKey('diary-blocks'),
              controller: _blocks,
              style: const TextStyle(fontSize: 12),
              decoration: const InputDecoration(
                isDense: true,
                hintText:
                    'Blocks, e.g. KBT, Target:Jeremy (empty = all tagged)',
                hintStyle: TextStyle(fontSize: 12),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
              ),
              onSubmitted: (_) => _saveBlocks(),
              onTapOutside: (_) => _saveBlocks(),
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            key: const ValueKey('diary-transfer'),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 28),
            tooltip: 'List what was done since the previous same action',
            onPressed: _run,
            icon: Semantics(
              label: 'What is done?',
              child: CustomPaint(
                size: const Size.square(20),
                painter: _WhatIsDoneGlyph(
                  IconTheme.of(context).color ?? Colors.black,
                ),
              ),
            ),
          ),
          if (widget.afterIcon != null) widget.afterIcon!,
        ],
      ),
    );
  }
}

/// The "What is done?" icon: three text lines and a thin arrow with a small
/// filled head pointing down, drawn on a 24-unit grid like the Material icons.
class _WhatIsDoneGlyph extends CustomPainter {
  const _WhatIsDoneGlyph(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final lines = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (final y in const [6.0, 12.0, 18.0]) {
      canvas.drawLine(Offset(3, y), Offset(13, y), lines);
    }
    final shaft = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(const Offset(19, 4), const Offset(19, 15), shaft);
    final head = Path()
      ..moveTo(15.5, 14.5)
      ..lineTo(22.5, 14.5)
      ..lineTo(19, 20)
      ..close();
    canvas.drawPath(head, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_WhatIsDoneGlyph old) => old.color != color;
}
