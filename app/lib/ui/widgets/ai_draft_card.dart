import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ids.dart';
import '../../core/time_codec.dart';
import '../../data/database.dart';
import '../../domain/ai/action_creator.dart' show kNewActionHalfSpan;
import '../../domain/ai/ai_draft.dart';
import '../../domain/ai/alias_source.dart';
import '../../domain/ai/receipt_memory.dart';
import '../../domain/ai/ai_protocol.dart';
import '../ai_providers.dart';
import '../open_entity.dart';
import '../time_format.dart';
import 'ai_category_chooser.dart';
import 'ai_line_editor.dart';
import 'ai_message_widgets.dart';
import 'ai_statement_card.dart';
import 'app_toast.dart';
import '../dialog_stack.dart';

String _fmt(double? v) {
  if (v == null) return '-';
  final s = v.toStringAsFixed(2);
  return s.endsWith('.00') ? s.substring(0, s.length - 3) : s;
}

/// A quantity: up to 3 decimals, no trailing zeros.
String _qty(double? v) {
  if (v == null) return '?';
  return v.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
}

double _round(double v, int digits) {
  var f = 1.0;
  for (var i = 0; i < digits; i++) {
    f *= 10;
  }
  return (v * f).round() / f;
}

String _unitLabel(String? unit) => switch (unit) {
  'kilogram' => 'kg',
  'piece' => 'pcs',
  null || '' => 'kg',
  final u => u,
};

String _day(DateTime utc) {
  final d = utc.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)}';
}

/// The draft (a [DraftCard] in `content_json`): header, lines, sum check, action
/// and rate summary, and Confirm / Reject. Every line is an EDITABLE suggestion:
/// tap its category (offered list, search, or "create"), its quantity, its unit
/// or its price to change it. The printed amount of a line stays fixed, so
/// changing the quantity recomputes the price and the other way round. The edits
/// are sent with Confirm; nothing is written before. Once the user decided (or the
/// hub already committed), the buttons are replaced by the decision.
class AiDraftCard extends ConsumerStatefulWidget {
  const AiDraftCard({
    super.key,
    required this.message,
    required this.decision,
    this.latest = true,
  });

  final AiMessage message;

  /// The user's decision on this draft, or null while none was sent.
  final ConfirmDecision? decision;

  /// Only the newest pending draft carries the plain `ai-draft-*` keys.
  final bool latest;

  @override
  ConsumerState<AiDraftCard> createState() => _AiDraftCardState();
}

class _AiDraftCardState extends ConsumerState<AiDraftCard> {
  bool _busy = false;

  AiDraftEditsNotifier get _store =>
      ref.read(aiDraftEditsProvider(widget.message.id).notifier);
  Map<int, LineEdit> get _edits =>
      ref.read(aiDraftEditsProvider(widget.message.id)).edits;
  Map<int, String> get _categoryNames =>
      ref.read(aiDraftEditsProvider(widget.message.id)).categoryNames;

  String _key(String base) =>
      widget.latest ? base : '$base-${widget.message.id}';

  /// The lines' sum as the user sees it now (deleted misread lines out, added
  /// lines in) against the printed total: null when it matches (or the draft
  /// has no sum check), else what the warning shows.
  ({double lines, double? expected})? _mismatch(DraftCard draft) {
    final sum = draft.sum;
    if (sum == null || draft.mismatchAccepted) return null;
    final state = ref.read(aiDraftEditsProvider(widget.message.id));
    final shown = [for (final l in draft.lines) if (!l.skipped) l];
    final changed = state.added.isNotEmpty ||
        shown.any((l) => state.edits[l.index]?.misread == true);
    if (!changed) {
      return sum.ok ? null : (lines: sum.linesSum, expected: sum.expected);
    }
    final lines = _round(
      [
        for (final l in shown)
          if (state.edits[l.index]?.misread != true) l.amount,
        for (final a in state.added) a.amount,
      ].fold<double>(0, (x, y) => x + y),
      2,
    );
    final expected = sum.expected;
    // Same tolerance as the hub's sum check (verifySum: 0.02).
    if (expected != null && (lines - expected).abs() <= 0.02 + 1e-9) return null;
    return (lines: lines, expected: expected);
  }

  Future<void> _decide(bool confirm) async {
    if (_busy) return;
    final overlay = rootOverlayOf(context);
    final service = ref.read(aiChatServiceProvider);
    final store = _store;
    var acceptMismatch = false;
    if (confirm) {
      final draft = DraftCard.fromJson(aiContent(widget.message));
      final gap = _mismatch(draft);
      if (gap != null) {
        final choice = await showStackedDialog<_MismatchChoice>(
          context: context,
          builder: (_) => _MismatchDialog(
            lines: gap.lines,
            expected: gap.expected,
            currency: draft.currency,
          ),
        );
        if (!mounted || choice == null) return;
        if (choice == _MismatchChoice.addDifference) {
          // The missing part becomes a line of its own (the hub asks its
          // category); the user confirms again once it is there.
          store.addLine(
            AddedLine(
              name: 'Unrecognised line',
              amount: _round(gap.expected! - gap.lines, 2),
            ),
            null,
          );
          return;
        }
        acceptMismatch = true;
      }
    }
    setState(() => _busy = true);
    try {
      if (confirm) {
        await service.confirmDraft(
          widget.message.id,
          edits: _edits.values.toList(),
          added: ref.read(aiDraftEditsProvider(widget.message.id)).added,
          acceptMismatch: acceptMismatch,
        );
      } else {
        await service.rejectDraft(widget.message.id);
      }
      store.clear();
    } catch (e) {
      showInfoToast(overlay, '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The edit of [line] with the given fields replaced (the others kept).
  LineEdit _merged(
    DraftLine line, {
    bool category = false,
    String? categoryId,
    String? newName,
    NewCategoryPlace? newPlace,
    double? quantity,
    double? unitPrice,
    String? unit,
  }) {
    final p = _edits[line.index];
    return LineEdit(
      index: line.index,
      categoryId: category ? categoryId : p?.categoryId,
      newName: category ? newName : p?.newName,
      newPlace: category ? newPlace : p?.newPlace,
      quantity: quantity ?? p?.quantity,
      unitPrice: unitPrice ?? p?.unitPrice,
      unit: unit ?? p?.unit,
      misread: p?.misread ?? false,
    );
  }

  /// The OCR misread this line: it is dropped on Confirm and the printed total
  /// stays what it is.
  void _delete(DraftLine line) {
    final p = _edits[line.index];
    _store.setEdit(
      line.index,
      LineEdit(
        index: line.index,
        categoryId: p?.categoryId,
        newName: p?.newName,
        newPlace: p?.newPlace,
        quantity: p?.quantity,
        unitPrice: p?.unitPrice,
        unit: p?.unit,
        misread: true,
      ),
    );
  }

  void _undoDelete(DraftLine line) {
    final p = _edits[line.index];
    if (p == null) return;
    final plain = p.categoryId == null &&
        p.newName == null &&
        p.newPlace == null &&
        p.quantity == null &&
        p.unitPrice == null &&
        p.unit == null;
    _store.setEdit(
      line.index,
      plain
          ? null
          : LineEdit(
              index: p.index,
              categoryId: p.categoryId,
              newName: p.newName,
              newPlace: p.newPlace,
              quantity: p.quantity,
              unitPrice: p.unitPrice,
              unit: p.unit,
            ),
    );
  }

  Future<void> _addLine(String currency) async {
    final r = await showStackedDialog<_AddedLineResult>(
      context: context,
      builder: (_) => _AddLineDialog(currency: currency),
    );
    if (r == null || !mounted) return;
    final cat = r.category;
    _store.addLine(
      AddedLine(
        name: r.name,
        amount: r.amount,
        categoryId: cat == null ? null : (cat.place == null ? cat.id : cat.place!.anchorId),
        newName: cat?.newName,
        newPlace: cat?.place,
      ),
      cat == null
          ? null
          : cat.newName == null
          ? cat.name
          : cat.placeLabel == null
          ? '${cat.newName} (new)'
          : '${cat.newName} (new, in ${cat.placeLabel})',
    );
  }

  void _setQuantity(DraftLine line, double q) => _store.apply(
    edits: {
      line.index: _merged(
        line,
        quantity: q,
        unitPrice: _round(line.amount / q, 4),
      ),
    },
  );

  void _setPrice(DraftLine line, double p) => _store.apply(
    edits: {
      line.index: _merged(
        line,
        unitPrice: p,
        quantity: _round(line.amount / p, 4),
      ),
    },
  );

  void _toggleUnit(DraftLine line) {
    final now = _edits[line.index]?.unit ?? line.unit;
    _store.apply(
      edits: {
        line.index: _merged(line, unit: now == 'piece' ? 'kilogram' : 'piece'),
      },
    );
  }

  Future<void> _pickCategory(DraftLine line) async {
    final r = await showAiCategoryChooser(context, line: line);
    if (r == null || !mounted) return;
    final twins = [
      for (final l in DraftCard.fromJson(aiContent(widget.message)).lines)
        if (l.index != line.index &&
            !l.skipped &&
            !l.committed &&
            productKey(l.name) == productKey(line.name))
          l,
    ];
    final edits = <int, LineEdit>{};
    final names = <int, String>{};
    for (final l in [line, ...twins]) {
      // A twin keeps a category the user already chose for it.
      if (l != line && (_edits[l.index]?.categoryId != null || _edits[l.index]?.newPlace != null)) {
        continue;
      }
      edits[l.index] = _merged(
        l,
        category: true,
        // An older hub reads only the group: the place's own parent.
        categoryId: r.place == null ? r.id : r.place!.anchorId,
        newName: r.newName,
        newPlace: r.place,
      );
      names[l.index] = r.newName == null
          ? r.name
          : r.placeLabel == null
          ? '${r.newName} (new)'
          : '${r.newName} (new, in ${r.placeLabel})';
    }
    _store.apply(edits: edits, categoryNames: names);
  }

  Future<void> _editLine(DraftLine line) async {
    final r = await showAiLineEditor(
      context,
      line: line,
      current: _edits[line.index],
      categoryName: _categoryNames[line.index] ?? line.categoryName,
    );
    if (r == null || !mounted) return;
    _store.apply(
      edits: {
        line.index: _merged(
          line,
          category: r.edit.categoryId != null,
          categoryId: r.edit.categoryId,
          newName: null,
          quantity: r.edit.quantity,
          unitPrice: r.edit.unitPrice,
        ),
      },
      categoryNames: {
        if (r.categoryName != null) line.index: r.categoryName!,
      },
    );
  }

  bool _hasTwins(List<DraftLine> lines) {
    final seen = <String>{};
    for (final l in lines) {
      if (!seen.add(productKey(l.name))) return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    // A bank statement's summary is its own card.
    if (aiContent(widget.message)['type'] == 'statement') {
      return AiStatementCard(
        message: widget.message,
        decision: widget.decision,
        latest: widget.latest,
      );
    }
    final draft = DraftCard.fromJson(aiContent(widget.message));
    final theme = Theme.of(context);
    final editState = ref.watch(aiDraftEditsProvider(widget.message.id));
    final edits = editState.edits;
    // A Confirm stopped by the sum check left the hub's flags set on older
    // drafts: that draft still waits for the user.
    final decided = widget.decision != null ||
        ((draft.userConfirmed || draft.confirmed) && !draft.sumBlocks);
    final shown = [for (final l in draft.lines) if (!l.skipped) l];
    final added = editState.added;
    final deleted = [for (final l in shown) if (edits[l.index]?.misread == true) l];
    final canEdit = !decided;
    final sum = draft.sum;
    // Deleting a misread line or adding one changes the lines' sum on this
    // device only: the printed total (and the hub's text) stay as they are.
    final localSum = sum == null || (deleted.isEmpty && added.isEmpty)
        ? null
        : <double>[
            for (final l in shown)
              if (edits[l.index]?.misread != true) l.amount,
            for (final a in added) a.amount,
          ].fold<double>(0, (x, y) => x + y);
    final head = [
      if ((draft.merchant ?? '').isNotEmpty) draft.merchant!,
      _day(draft.at),
      if (sum != null) 'Total ${_fmt(sum.expected ?? sum.linesSum)} ${draft.currency}',
    ].join('  -  ');
    return AiBubbleFrame(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(head, style: theme.textTheme.titleSmall),
          if (!decided)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'Check the suggestions: tap a category, quantity, unit or price to change it.',
                style: theme.textTheme.bodySmall,
              ),
            ),
          if (draft.seen != null && !decided)
            _SeenPanel(
              keyOf: _key,
              seen: SeenReceipt.fromJson(draft.seen!),
              currency: draft.currency,
            ),
          if (!decided && _hasTwins(shown))
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                'Lines with the same name share one category.',
                style: theme.textTheme.bodySmall,
              ),
            ),
          const SizedBox(height: 6),
          for (final l in shown)
            if (edits[l.index]?.misread == true)
              _RemovedRow(
                key: ValueKey(_key('ai-draft-undo-row-${l.index}')),
                undoKey: ValueKey(_key('ai-draft-line-undo-${l.index}')),
                name: l.displayName,
                enabled: canEdit,
                onUndo: () => _undoDelete(l),
              )
            else
              _LineRow(
              key: ValueKey(_key('ai-draft-line-${l.index}')),
              keyOf: _key,
              line: l,
              edit: edits[l.index],
              categoryName: editState.categoryNames[l.index],
              enabled: !(decided || l.committed),
              onName: () => _editLine(l),
              onCategory: () => _pickCategory(l),
              onQuantity: (v) => _setQuantity(l, v),
              onPrice: (v) => _setPrice(l, v),
              onUnit: () => _toggleUnit(l),
              onDelete: canEdit && !l.committed ? () => _delete(l) : null,
            ),
          for (var n = 0; n < added.length; n++)
            _AddedRow(
              key: ValueKey(_key('ai-draft-added-$n')),
              deleteKey: ValueKey(_key('ai-draft-added-delete-$n')),
              line: added[n],
              categoryName: editState.addedCategoryNames[n],
              enabled: canEdit,
              onDelete: () => _store.removeAdded(n),
            ),
          if (canEdit)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: ValueKey(_key('ai-draft-add-line')),
                onPressed: _busy ? null : () => _addLine(draft.currency),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Add line'),
              ),
            ),
          if (localSum != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                key: ValueKey(_key('ai-draft-sum')),
                sum!.expected == null
                    ? 'Lines ${_fmt(localSum)} ${draft.currency}'
                    : 'Lines ${_fmt(localSum)} of ${_fmt(sum.expected)} ${draft.currency}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: sum.expected != null && (localSum - sum.expected!).abs() >= 0.015
                      ? theme.colorScheme.error
                      : null,
                ),
              ),
            )
          else if (sum != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                key: ValueKey(_key('ai-draft-sum')),
                sum.ok
                    ? 'Lines add up to ${_fmt(sum.linesSum)} ${draft.currency}'
                    : 'Sum mismatch: lines ${_fmt(sum.linesSum)}, '
                          'receipt ${_fmt(sum.expected)}'
                          '${decided ? '' : '. Tap a line name to fix its amounts.'}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: sum.ok ? null : theme.colorScheme.error,
                ),
              ),
            ),
          if (draft.action != null)
            _DraftActionLine(
              action: draft.action!,
              at: draft.at,
              // Confirm gives a new action this id (`_ensureAction`).
              createdId: widget.message.jobId == null
                  ? null
                  : deriveId(widget.message.jobId!, 'action'),
              keyName: _key('ai-draft-action'),
            ),
          if (draft.action != null || draft.useAccountName != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                [
                  if (draft.useAccountName != null)
                    'Account: ${draft.useAccountName}',
                  'Rate: ${draft.fxSource}',
                ].join('   '),
                key: ValueKey(_key('ai-draft-summary')),
                style: theme.textTheme.bodySmall,
              ),
            ),
          if (draft.duplicate)
            Text(
              'Looks like a duplicate of an earlier receipt',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          for (final n in draft.notes)
            Text(n, style: theme.textTheme.bodySmall),
          const SizedBox(height: 6),
          if (!decided)
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  key: ValueKey(_key('ai-draft-confirm')),
                  onPressed: _busy ? null : () => _decide(true),
                  child: Text(
                    edits.isEmpty
                        ? 'Confirm'
                        : 'Confirm (${edits.length} edited)',
                  ),
                ),
                OutlinedButton(
                  key: ValueKey(_key('ai-draft-reject')),
                  onPressed: _busy ? null : () => _decide(false),
                  child: const Text('Reject'),
                ),
              ],
            )
          else
            Text(
              widget.decision?.confirm == false ? 'Rejected' : 'Confirmed',
              style: theme.textTheme.labelMedium,
            ),
        ],
      ),
    );
  }
}

/// What was saved the first time this receipt was confirmed (read-only); the
/// question card below asks what to do with the copy.
/// `Action: <name> · <start → end>` of the action the purchase goes to. An
/// action that exists here shows its live name and schedule and opens its edit
/// menu on tap; a new one (created only by Confirm) shows the span Confirm will
/// give it and is not tappable.
class _DraftActionLine extends ConsumerWidget {
  const _DraftActionLine({
    required this.action,
    required this.at,
    required this.createdId,
    required this.keyName,
  });

  final DraftAction action;
  final DateTime at;
  final String? createdId;
  final String keyName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final id = action.id ?? (action.isNew ? createdId : null);
    final row = id == null ? null : ref.watch(aiDraftActionProvider(id)).asData?.value;
    final String text;
    if (row != null) {
      final when = formatShortSchedule(
        dateTimeFromDb(row.startAt),
        dateTimeFromDb(row.endAt),
        isAllDay: row.isAllDay,
      );
      text = 'Action: ${row.name}${when == null ? '' : ' · $when'}';
    } else {
      final when = action.isNew
          ? formatShortSchedule(at.subtract(kNewActionHalfSpan), at.add(kNewActionHalfSpan))
          : null;
      text = 'Action: ${action.name}${action.isNew ? ' (new)' : ''}'
          '${when == null ? '' : ' · $when'}';
    }
    final label = Text(
      text,
      key: ValueKey(keyName),
      style: row == null
          ? theme.textTheme.bodySmall
          : theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.primary,
              decoration: TextDecoration.underline,
              decorationColor: theme.colorScheme.primary,
            ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: row == null
          ? label
          : InkWell(
              onTap: () => openActionById(context, ref, row.id),
              child: label,
            ),
    );
  }
}

class _SeenPanel extends StatelessWidget {
  const _SeenPanel({required this.keyOf, required this.seen, required this.currency});

  final String Function(String) keyOf;
  final SeenReceipt seen;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: ValueKey(keyOf('ai-seen')),
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Already saved from this receipt${seen.at == null ? '' : ' (${_day(seen.at!)})'}:',
            style: theme.textTheme.labelMedium,
          ),
          for (var i = 0; i < seen.lines.length; i++)
            Text(
              key: ValueKey(keyOf('ai-seen-line-$i')),
              '${seen.lines[i].name}  ->  ${seen.lines[i].category ?? '?'}  '
              '${_qty(seen.lines[i].quantity)} x ${_fmt(seen.lines[i].unitPrice)} '
              '= ${_fmt(seen.lines[i].amount)} $currency',
              style: theme.textTheme.bodySmall,
            ),
        ],
      ),
    );
  }
}

class _LineRow extends StatelessWidget {
  const _LineRow({
    super.key,
    required this.keyOf,
    required this.line,
    required this.edit,
    required this.categoryName,
    required this.enabled,
    required this.onName,
    required this.onCategory,
    required this.onQuantity,
    required this.onPrice,
    required this.onUnit,
    this.onDelete,
  });

  final VoidCallback? onDelete;
  final String Function(String) keyOf;
  final DraftLine line;
  final LineEdit? edit;
  final String? categoryName;
  final bool enabled;
  final VoidCallback onName;
  final VoidCallback onCategory;
  final ValueChanged<double> onQuantity;
  final ValueChanged<double> onPrice;
  final VoidCallback onUnit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final i = line.index;
    final qty = edit?.quantity ?? line.quantity;
    final price = edit?.unitPrice ?? line.unitPrice;
    final unit = edit?.unit ?? line.unit;
    final hasCategory = edit?.categoryId != null || line.categoryId != null || line.oneOffName != null;
    final cat = categoryName ?? line.categoryName ?? '?';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  key: ValueKey(keyOf('ai-line-name-$i')),
                  onTap: enabled ? onName : null,
                  child: Text(line.displayName, style: theme.textTheme.bodyMedium),
                ),
              ),
              if (onDelete != null)
                IconButton(
                  key: ValueKey(keyOf('ai-draft-line-delete-$i')),
                  tooltip: 'Remove this line (misread)',
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  icon: const Icon(Icons.delete_outline),
                  onPressed: onDelete,
                ),
            ],
          ),
          if (line.uaName != null && line.uaName != line.name)
            Text(
              line.name,
              key: ValueKey<String>('ai-line-printed-$i'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          const SizedBox(height: 2),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _Cell(
                key: ValueKey(keyOf('ai-cell-cat-$i')),
                text: cat,
                missing: !hasCategory,
                edited: edit?.categoryId != null,
                icon: Icons.arrow_drop_down,
                onTap: enabled ? onCategory : null,
              ),
              _NumCell(
                key: ValueKey(keyOf('ai-cell-qty-$i')),
                fieldKey: ValueKey(keyOf('ai-cell-qty-$i-field')),
                value: qty,
                text: _qty(qty),
                missing: qty == null,
                edited: edit?.quantity != null,
                onSubmit: enabled ? onQuantity : null,
              ),
              _Cell(
                key: ValueKey(keyOf('ai-cell-unit-$i')),
                text: _unitLabel(unit),
                edited: edit?.unit != null,
                onTap: enabled ? onUnit : null,
              ),
              const Text('×'),
              _NumCell(
                key: ValueKey(keyOf('ai-cell-price-$i')),
                fieldKey: ValueKey(keyOf('ai-cell-price-$i-field')),
                value: price,
                text: _fmt(price),
                missing: price == null,
                edited: edit?.unitPrice != null,
                onSubmit: enabled ? onPrice : null,
              ),
              Text('= ${_fmt(line.amount)}', style: theme.textTheme.bodyMedium),
            ],
          ),
          Wrap(
            spacing: 4,
            children: [
              if (line.suggested)
                _Badge(
                  line.confidence == null
                      ? 'suggested'
                      : 'suggested ${(line.confidence! * 100).round()}%',
                ),
              if (line.flags.contains(kFlagWeightGuess)) const _Badge('weight estimated'),
              if (line.newCategory) const _Badge('new category'),
              if (line.priceChange) const _Badge('price change'),
              if (line.needsAnswer && edit == null) const _Badge('needs answer'),
              if (edit != null) const _Badge('edited'),
              if (line.committed) const _Badge('recorded'),
            ],
          ),
        ],
      ),
    );
  }
}

/// A tappable value chip (category, unit). [missing]: nothing known yet.
class _Cell extends StatelessWidget {
  const _Cell({
    super.key,
    required this.text,
    required this.onTap,
    this.missing = false,
    this.edited = false,
    this.icon,
  });

  final String text;
  final VoidCallback? onTap;
  final bool missing;
  final bool edited;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = missing
        ? cs.errorContainer
        : edited
        ? cs.primaryContainer
        : cs.surfaceContainerHighest;
    return Material(
      color: color,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: Text(text, overflow: TextOverflow.ellipsis)),
              if (icon != null && onTap != null) Icon(icon, size: 16),
            ],
          ),
        ),
      ),
    );
  }
}

/// A number chip that turns into a small text field when tapped (Enter or tapping
/// away applies a valid positive number).
class _NumCell extends StatefulWidget {
  const _NumCell({
    super.key,
    required this.value,
    required this.text,
    required this.onSubmit,
    required this.fieldKey,
    this.missing = false,
    this.edited = false,
  });

  final Key fieldKey;
  final double? value;
  final String text;
  final ValueChanged<double>? onSubmit;
  final bool missing;
  final bool edited;

  @override
  State<_NumCell> createState() => _NumCellState();
}

class _NumCellState extends State<_NumCell> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && _editing) _commit();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _start() {
    _controller.text = widget.value == null ? '' : _qty(widget.value);
    _controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _controller.text.length,
    );
    setState(() => _editing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  void _commit() {
    if (!_editing) return;
    final v = double.tryParse(_controller.text.trim().replaceAll(',', '.'));
    setState(() => _editing = false);
    if (v != null && v > 0 && v != widget.value) widget.onSubmit?.call(v);
  }

  @override
  Widget build(BuildContext context) {
    if (_editing) {
      return SizedBox(
        width: 84,
        child: TextField(
          key: widget.fieldKey,
          controller: _controller,
          focusNode: _focus,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
          decoration: const InputDecoration(isDense: true),
          onSubmitted: (_) => _commit(),
        ),
      );
    }
    return _Cell(
      text: widget.text,
      missing: widget.missing,
      edited: widget.edited,
      onTap: widget.onSubmit == null ? null : _start,
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: cs.secondaryContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 11, color: cs.onSecondaryContainer),
      ),
    );
  }
}

/// A line the user removed as misread: a compact row with Undo.
class _RemovedRow extends StatelessWidget {
  const _RemovedRow({
    super.key,
    required this.undoKey,
    required this.name,
    required this.enabled,
    required this.onUndo,
  });

  final Key undoKey;
  final String name;
  final bool enabled;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Removed: $name',
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                decoration: TextDecoration.lineThrough,
              ),
            ),
          ),
          TextButton(
            key: undoKey,
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: enabled ? onUndo : null,
            child: const Text('Undo'),
          ),
        ],
      ),
    );
  }
}

/// A line the user added (missed by the OCR), with its own delete.
class _AddedRow extends StatelessWidget {
  const _AddedRow({
    super.key,
    required this.deleteKey,
    required this.line,
    required this.categoryName,
    required this.enabled,
    required this.onDelete,
  });

  final Key deleteKey;
  final AddedLine line;
  final String? categoryName;
  final bool enabled;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(line.name, style: theme.textTheme.bodyMedium),
                Wrap(
                  spacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _Cell(text: categoryName ?? '?', missing: categoryName == null, onTap: null),
                    Text('= ${_fmt(line.amount)}', style: theme.textTheme.bodyMedium),
                    const _Badge('added'),
                  ],
                ),
              ],
            ),
          ),
          if (enabled)
            IconButton(
              key: deleteKey,
              tooltip: 'Remove this line',
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              icon: const Icon(Icons.delete_outline),
              onPressed: onDelete,
            ),
        ],
      ),
    );
  }
}

typedef _AddedLineResult = ({String name, double amount, AiCategoryChoice? category});

/// Name, amount and (optional) category of a line the OCR missed.
enum _MismatchChoice { saveAnyway, addDifference }

/// Confirm while the lines do not add up to the receipt's total: the OCR or the
/// model may have misread the total, so the user can save as it is, add the
/// missing part as a line, or go back and fix the lines.
class _MismatchDialog extends StatelessWidget {
  const _MismatchDialog({
    required this.lines,
    required this.expected,
    required this.currency,
  });

  final double lines;
  final double? expected;
  final String currency;

  @override
  Widget build(BuildContext context) {
    final exp = expected;
    final missing = exp == null ? null : _round(exp - lines, 2);
    final text = exp == null
        ? 'The total of this receipt could not be read, so the lines '
              '(${_fmt(lines)} $currency) cannot be checked against it.\n\n'
              'Are you sure you want to save it as it is?'
        : 'The receipt total is ${_fmt(exp)} $currency, but the lines add up to '
              '${_fmt(lines)} $currency (difference ${_fmt(_round(lines - exp, 2))}). '
              '${missing! > 0 ? 'We expect more lines: some may have been missed. ' : 'Some line may be read wrong. '}'
              '\n\nAre you sure you want to save it at this stage?';
    return AlertDialog(
      key: const ValueKey('ai-mismatch-dialog'),
      title: const Text('Totals do not match'),
      content: SizedBox(width: 360, child: Text(text)),
      actions: [
        TextButton(
          key: const ValueKey('ai-mismatch-cancel'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        if (missing != null && missing > 0.02)
          TextButton(
            key: const ValueKey('ai-mismatch-add'),
            onPressed: () => Navigator.pop(context, _MismatchChoice.addDifference),
            child: Text('Add ${_fmt(missing)} $currency as a line'),
          ),
        FilledButton(
          key: const ValueKey('ai-mismatch-save'),
          onPressed: () => Navigator.pop(context, _MismatchChoice.saveAnyway),
          child: const Text('Save anyway'),
        ),
      ],
    );
  }
}

class _AddLineDialog extends StatefulWidget {
  const _AddLineDialog({required this.currency});

  final String currency;

  @override
  State<_AddLineDialog> createState() => _AddLineDialogState();
}

class _AddLineDialogState extends State<_AddLineDialog> {
  final _name = TextEditingController();
  final _amount = TextEditingController();
  AiCategoryChoice? _category;

  @override
  void dispose() {
    _name.dispose();
    _amount.dispose();
    super.dispose();
  }

  double? get _value => double.tryParse(_amount.text.trim().replaceAll(',', '.'));
  bool get _valid {
    final v = _value;
    return _name.text.trim().isNotEmpty && v != null && v.isFinite && v > 0;
  }

  Future<void> _pickCategory() async {
    final r = await showAiCategoryChooser(
      context,
      line: DraftLine(
        index: kAddedLineBase,
        raw: _name.text.trim(),
        name: _name.text.trim(),
        amount: _value ?? 0,
      ),
    );
    if (r != null && mounted) setState(() => _category = r);
  }

  @override
  Widget build(BuildContext context) {
    final c = _category;
    return AlertDialog(
      title: const Text('Add line'),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const ValueKey('ai-add-line-name'),
              controller: _name,
              maxLength: AddedLine.maxNameLength,
              decoration: const InputDecoration(labelText: 'Name', counterText: ''),
              onChanged: (_) => setState(() {}),
            ),
            TextField(
              key: const ValueKey('ai-add-line-amount'),
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
              decoration: InputDecoration(labelText: 'Amount (${widget.currency})'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            _Cell(
              key: const ValueKey('ai-add-line-category'),
              text: c == null ? 'Category' : (c.newName == null ? c.name : '${c.newName} (new)'),
              missing: c == null,
              icon: Icons.arrow_drop_down,
              onTap: _pickCategory,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('ai-add-line-ok'),
          onPressed: _valid
              ? () => Navigator.pop<_AddedLineResult>(
                  context,
                  (name: _name.text.trim(), amount: _value!, category: _category),
                )
              : null,
          child: const Text('Add'),
        ),
      ],
    );
  }
}
