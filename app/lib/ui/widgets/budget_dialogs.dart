import 'app_search_field.dart';
import 'dart:async' show unawaited;
import 'dart:io' show Platform;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/number_rules.dart';
import '../../core/text_rules.dart';
import '../../core/time_codec.dart';
import '../../data/database.dart';
import '../../domain/budget_rules.dart';
import '../../domain/action_service.dart' show ActionDraft;
import '../../domain/budget_service.dart';
import '../../domain/name_sort.dart';
import '../account_icon_codec.dart';
import '../budget_category_rows.dart' show categoryLine, percentSourceOf;
import '../budget_providers.dart';
import '../dialog_stack.dart';
import '../layout.dart';
import '../open_entity.dart';
import '../providers.dart';
import '../shortcut_keys.dart';
import '../undo.dart' show offerUndo, undoHistoryProvider;
import 'account_icon.dart';
import 'action_editor.dart' show ActionEditorDialog;
import 'action_picker_dialog.dart';
import 'app_toast.dart';
import 'budget_format.dart';
import 'category_transactions_panel.dart';
import 'param_icons.dart';
import '../theme/glass_theme.dart';
import '../time_format.dart' show formatUtcDateTime;
import 'glass_pill_selector.dart';
import 'emoji_picker_button.dart';
import 'label_icon.dart';
import 'section_block.dart';

const _dialogWidth = 440.0;

/// 440 px on a wide window, the room a phone leaves otherwise.
Widget _dialogBody(List<Widget> children) => Builder(
  builder: (context) => SizedBox(
    width: dialogWidth(context, _dialogWidth),
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    ),
  ),
);

const _gap = SizedBox(height: 16);

/// A dialog group: on the phone a [SectionBlock] with a short header (the
/// leading gap is dropped, the block's margin separates it); on a wide window
/// the children exactly as given.
List<Widget> _sec(BuildContext context, String header, List<Widget> kids) {
  if (!usePhoneLayout(context)) return kids;
  final body = kids.isNotEmpty && identical(kids.first, _gap)
      ? kids.sublist(1)
      : kids;
  final g = context.glass;
  return [
    SectionBlock(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            header,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: g.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          ...body,
        ],
      ),
    ),
  ];
}

/// Fields side by side with the given flex values; one per line on a phone
/// narrower than ~360 px of dialog content.
Widget _fieldRow(
  BuildContext context,
  List<Widget> fields, {
  List<int>? flex,
  double gap = 12,
  CrossAxisAlignment align = CrossAxisAlignment.start,
}) {
  if (usePhoneLayout(context) && dialogWidth(context, _dialogWidth) < 360) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < fields.length; i++) ...[
          if (i > 0) const SizedBox(height: 12),
          fields[i],
        ],
      ],
    );
  }
  return Row(
    crossAxisAlignment: align,
    children: [
      for (var i = 0; i < fields.length; i++) ...[
        if (i > 0) SizedBox(width: gap),
        Expanded(flex: flex == null ? 1 : flex[i], child: fields[i]),
      ],
    ],
  );
}

/// Opens a category in its editor (used by every place that shows one).
Future<void> openBudgetCategoryById(
  BuildContext context,
  WidgetRef ref,
  String id,
) async {
  final db = ref.read(databaseProvider);
  final row = await (db.select(
    db.budgetCategoriesTable,
  )..where((t) => t.id.equals(id))).getSingleOrNull();
  if (!context.mounted) return;
  if (row == null) return showMissingToast(context, 'category');
  await BudgetCategoryDialog.show(context, existing: row);
}

/// Searchable list of categories; returns the chosen id. [leavesOnly] hides
/// groups (only leaves can hold transactions or be a percent source).
///
/// [excludeIds] are never offered; [allowNone] pins a "- top level -" row on
/// top that returns [kPickedNoCategory] (an empty string, so null still means
/// "cancelled").
const String kPickedNoCategory = '';

Future<String?> pickBudgetCategory(
  BuildContext context, {
  bool leavesOnly = true,
  String? excludeId,
  Set<String> excludeIds = const {},
  bool allowNone = false,
  bool allowCreate = false,
}) => showStackedDialog<String>(
  context: context,
  builder: (_) => _CategoryPickerDialog(
    leavesOnly: leavesOnly,
    excludeIds: {...excludeIds, ?excludeId},
    allowNone: allowNone,
    allowCreate: allowCreate,
  ),
);

class _CategoryPickerDialog extends ConsumerStatefulWidget {
  const _CategoryPickerDialog({
    required this.leavesOnly,
    required this.excludeIds,
    required this.allowNone,
    required this.allowCreate,
  });

  final bool leavesOnly;
  final Set<String> excludeIds;
  final bool allowNone;

  /// A pinned "Create new category" row (opens the category dialog and returns
  /// the new id), like "Create new transaction" in the action editor's picker.
  final bool allowCreate;

  @override
  ConsumerState<_CategoryPickerDialog> createState() =>
      _CategoryPickerDialogState();
}

class _CategoryPickerDialogState extends ConsumerState<_CategoryPickerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(budgetCategoriesProvider).value ?? const [];
    final parents = {
      for (final c in all)
        if (c.parentId != null) c.parentId!,
    };
    final byId = {for (final c in all) c.id: c};
    final rows = [
      for (final c in all)
        if (!widget.excludeIds.contains(c.id) &&
            (!widget.leavesOnly || !parents.contains(c.id)) &&
            c.name.toLowerCase().contains(_query))
          c,
    ]..sort((a, b) => compareIgnoringEmoji(a.name, b.name));
    return AlertDialog(
      title: const Text('Pick a category'),
      content: SizedBox(
        width: _dialogWidth,
        height: 380,
        child: Column(
          children: [
            AppSearchField(
              key: const ValueKey('budget-category-search'),
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'Search',
                prefixIcon: Icon(Icons.search),
                isDense: true,
              ),
              onChanged: (v) => setState(() => _query = v.toLowerCase()),
            ),
            Expanded(
              child: rows.isEmpty &&
                      !(widget.allowNone && _query.isEmpty) &&
                      !widget.allowCreate
                  ? const Center(child: Text('No categories'))
                  : ListView(
                      children: [
                        if (widget.allowCreate)
                          ListTile(
                            key: const ValueKey('pick-category-new'),
                            dense: true,
                            leading: const Icon(Icons.add),
                            title: const Text('Create new category'),
                            onTap: () async {
                              final navigator = Navigator.of(context);
                              final id = await BudgetCategoryDialog.show(
                                context,
                              );
                              if (id != null) navigator.pop(id);
                            },
                          ),
                        if (widget.allowNone && _query.isEmpty)
                          ListTile(
                            key: const ValueKey('pick-category-none'),
                            dense: true,
                            leading: const Icon(Icons.vertical_align_top),
                            title: const Text('— top level —'),
                            onTap: () =>
                                Navigator.of(context).pop(kPickedNoCategory),
                          ),
                        for (final c in rows)
                          ListTile(
                            key: ValueKey('pick-category-${c.id}'),
                            dense: true,
                            title: Text(c.name),
                            // Where it sits, and "price × units per unit each
                            // N months" so similar names can be told apart.
                            subtitle: switch ([
                              if (c.parentId != null) byId[c.parentId]?.name,
                              categoryLine(
                                c,
                                percentOf: percentSourceOf(c, byId),
                              ),
                            ].whereType<String>().where((s) => s.isNotEmpty)) {
                              final parts when parts.isEmpty => null,
                              final parts => Text(parts.join(' · ')),
                            },
                            onTap: () => Navigator.of(context).pop(c.id),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

// ---- accounts ---------------------------------------------------------------

class BudgetAccountDialog extends ConsumerStatefulWidget {
  const BudgetAccountDialog({super.key, this.existing});

  final BudgetAccount? existing;

  static Future<void> show(BuildContext context, {BudgetAccount? existing}) =>
      showStackedDialog<void>(
        context: context,
        builder: (_) => BudgetAccountDialog(existing: existing),
      );

  @override
  ConsumerState<BudgetAccountDialog> createState() =>
      _BudgetAccountDialogState();
}

class _BudgetAccountDialogState extends ConsumerState<BudgetAccountDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _type = TextEditingController(text: widget.existing?.type);
  late final _currency = TextEditingController(
    text: widget.existing?.currency ?? '',
  );
  late final _rate = TextEditingController(
    text: budgetNumber(widget.existing?.rateToBase ?? 1),
  );
  late final _opening = TextEditingController(
    text: budgetNumber(widget.existing?.openingBalance ?? 0),
  );

  /// The account's picture (base64 PNG), whether the user changed it in this
  /// dialog, and the reason a chosen file was refused.
  late String? _icon = widget.existing?.icon;
  bool _iconTouched = false;
  String? _iconError;

  @override
  void dispose() {
    for (final c in [_name, _type, _currency, _rate, _opening]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Deletes this account (its transactions and categories keep existing
  /// without it; Undo restores everything) and closes the dialog.
  Future<void> _delete() async {
    final a = widget.existing!;
    final overlay = rootOverlayOf(context);
    final navigator = Navigator.of(context);
    final service = ref.read(budgetServiceProvider);
    final history = ref.read(undoHistoryProvider.notifier);
    final undo = await service.deleteAccount(a.id);
    if (undo == null) return;
    navigator.pop();
    offerUndo(
      overlay,
      history,
      'Deleted "${a.name}"',
      () => service.undoDeleteAccount(undo),
    );
  }

  Future<void> _pickIcon() async {
    // On a phone the icon may come from the Photo library or from Files; on
    // the desktop there is only the file dialog.
    var pick = ref.read(accountIconPickerProvider);
    if (Platform.isIOS || Platform.isAndroid) {
      final photos = ref.read(accountIconPhotoPickerProvider);
      final fromPhotos = await showStackedDialog<bool>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('Account icon'),
          children: [
            SimpleDialogOption(
              key: const ValueKey('icon-from-photos'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const ListTile(
                leading: Icon(Icons.photo_library_outlined),
                title: Text('Photo library'),
              ),
            ),
            SimpleDialogOption(
              key: const ValueKey('icon-from-files'),
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const ListTile(
                leading: Icon(Icons.folder_outlined),
                title: Text('Files'),
              ),
            ),
          ],
        ),
      );
      if (fromPhotos == null || !mounted) return;
      if (fromPhotos) pick = photos;
    }
    final bytes = await pick();
    if (bytes == null || !mounted) return;
    try {
      final encoded = await encodeAccountIcon(bytes);
      if (!mounted) return;
      setState(() {
        _icon = encoded;
        _iconTouched = true;
        _iconError = null;
      });
    } on AccountIconException catch (e) {
      if (mounted) setState(() => _iconError = e.message);
    }
  }

  /// Set by Ctrl+S on a NEW account: later saves update this row.
  String? _savedId;

  late final Map<ShortcutActivator, VoidCallback> _keys = {
    primaryActivator(LogicalKeyboardKey.keyS): _saveStay,
    primaryActivator(LogicalKeyboardKey.enter): _save,
    primaryActivator(LogicalKeyboardKey.numpadEnter): _save,
  };

  Future<void> _save() async {
    final navigator = Navigator.of(context);
    if (await _write()) navigator.pop();
  }

  /// Ctrl+S: the same write, the dialog stays open and a toast confirms.
  Future<void> _saveStay() async {
    final overlay = rootOverlayOf(context);
    if (await _write()) showInfoToast(overlay, 'Saved');
  }

  Future<bool> _write() async {
    if (!_form.currentState!.validate()) return false;
    _savedId = await ref
        .read(budgetServiceProvider)
        .saveAccount(
          id: widget.existing?.id ?? _savedId,
          name: _name.text,
          type: _type.text,
          currency: _currency.text,
          rateToBase: parseBudgetNumber(_rate.text)!,
          openingBalance: parseBudgetNumber(_opening.text) ?? 0,
          icon: _iconTouched ? Value(_icon) : const Value.absent(),
        );
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final base = ref.watch(budgetSettingsProvider).value?.baseCurrency ?? 'EUR';
    String? number(String? v, {bool positive = false}) {
      final n = parseBudgetNumber(v ?? '');
      if (n == null) return 'Enter a number';
      if (positive && !(n > 0)) return 'Must be above 0';
      return null;
    }

    return CallbackShortcuts(bindings: _keys, child: AlertDialog(
      title: Row(
        children: [
          Expanded(
            child: Text(
              widget.existing == null ? 'New account' : 'Edit account',
            ),
          ),
          // The delete lives here (red, top-right, like the other edit menus),
          // not on the list cards.
          if (widget.existing != null)
            IconButton(
              key: const ValueKey('account-delete'),
              tooltip: 'Delete',
              color: Theme.of(context).colorScheme.error,
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: _delete,
            ),
        ],
      ),
      content: Form(
        key: _form,
        child: _dialogBody([
          // The picture: shown next to the name wherever the account appears.
          Row(
            children: [
              AccountIcon(
                key: const ValueKey('account-icon-preview'),
                icon: _icon,
                size: 56,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    OutlinedButton.icon(
                      key: const ValueKey('account-icon-pick'),
                      icon: const Icon(Icons.image_outlined),
                      label: Text(_icon == null ? 'Choose image…' : 'Change'),
                      onPressed: _pickIcon,
                    ),
                    if (_icon != null)
                      TextButton(
                        key: const ValueKey('account-icon-remove'),
                        onPressed: () => setState(() {
                          _icon = null;
                          _iconTouched = true;
                          _iconError = null;
                        }),
                        child: const Text('Remove'),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (_iconError != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _iconError!,
                key: const ValueKey('account-icon-error'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ..._sec(context, 'Details', [
            _gap,
            TextFormField(
              key: const ValueKey('account-name'),
              controller: _name,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Name'),
              validator: (v) =>
                  nameFieldError(v, required: 'Name is required'),
              onFieldSubmitted: (_) => _save(),
            ),
            _gap,
            TextFormField(
              controller: _type,
              decoration: const InputDecoration(
                labelText: 'Type (optional)',
                hintText: 'electronic money / cash / crypto',
              ),
            ),
          ]),
          ..._sec(context, 'Currency & balance', [
            _gap,
            // Currency and rate share a line (equal height: the hint is under
            // the row, not under one field).
            _fieldRow(
              context,
              [
                TextFormField(
                  key: const ValueKey('account-currency'),
                  controller: _currency,
                  textCapitalization: TextCapitalization.characters,
                  decoration: const InputDecoration(labelText: 'Currency'),
                  validator: (v) =>
                      (v ?? '').trim().isEmpty ? 'Required' : null,
                ),
                TextFormField(
                  key: const ValueKey('account-rate'),
                  controller: _rate,
                  decoration: InputDecoration(
                    labelText: 'Rate (per 1 $base)',
                  ),
                  validator: (v) => number(v, positive: true),
                ),
              ],
              flex: const [2, 3],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6, left: 4),
              child: Text(
                'e.g. 40 = 40 of this currency per 1 $base',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            _gap,
            TextFormField(
              key: const ValueKey('account-opening'),
              controller: _opening,
              decoration: const InputDecoration(
                labelText: 'Opening balance',
                helperText:
                    'Balance = opening balance + transactions up to today',
                helperMaxLines: 2,
              ),
              validator: number,
              onFieldSubmitted: (_) => _save(),
            ),
          ]),
        ]),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('account-save'),
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    ));
  }
}

// ---- categories -------------------------------------------------------------

class BudgetCategoryDialog extends ConsumerStatefulWidget {
  const BudgetCategoryDialog({super.key, this.existing, this.parentId});

  final BudgetCategory? existing;

  /// Preselected parent for "add sub-category".
  final String? parentId;

  /// Resolves to the saved category's id (null = cancelled or deleted).
  static Future<String?> show(
    BuildContext context, {
    BudgetCategory? existing,
    String? parentId,
  }) => showStackedDialog<String>(
    context: context,
    builder: (_) =>
        BudgetCategoryDialog(existing: existing, parentId: parentId),
  );

  @override
  ConsumerState<BudgetCategoryDialog> createState() =>
      _BudgetCategoryDialogState();
}

class _BudgetCategoryDialogState extends ConsumerState<BudgetCategoryDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.name);
  late final _price = TextEditingController(text: _opt(widget.existing?.price));
  late final _percent = TextEditingController(
    text: _opt(widget.existing?.percent),
  );
  late final _frequency = TextEditingController(
    text: _opt(widget.existing?.frequencyMonths),
  );
  late final _units = TextEditingController(
    text: _opt(widget.existing?.unitsPerMonth),
  );
  late bool _isIncome = widget.existing?.isIncome ?? false;
  late bool _oneTime = widget.existing?.oneTime ?? false;
  late BudgetUnit _unit = BudgetUnit.fromDb(widget.existing?.unit ?? 'month');
  late DateTime? _end = dateTimeFromDb(widget.existing?.endDate);
  late String? _parentId = widget.existing?.parentId ?? widget.parentId;
  late String? _percentOfId = widget.existing?.countPercentOfId;
  late String? _countAccount = widget.existing?.accountCountId;
  late String? _useAccount = widget.existing?.accountUseId;
  String? _error;

  static String _opt(double? v) => v == null ? '' : budgetNumber(v);

  @override
  void dispose() {
    for (final c in [_name, _price, _percent, _frequency, _units]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Set by Ctrl+S on a NEW category: later saves update this row.
  String? _savedId;

  CategoryInput _input(String? parentId) => CategoryInput(
    id: widget.existing?.id ?? _savedId,
    name: _name.text,
    isIncome: _isIncome,
    oneTime: _oneTime,
    unit: _unit,
    endDate: _end,
    price: _unit == BudgetUnit.percentPerMonth
        ? null
        : parseBudgetNumber(_price.text),
    percent: _unit == BudgetUnit.percentPerMonth
        ? parseBudgetNumber(_percent.text)
        : null,
    frequencyMonths: parseBudgetNumber(_frequency.text),
    unitsPerMonth: parseBudgetNumber(_units.text),
    parentId: parentId,
    countPercentOfId: _percentOfId,
    accountCountId: _countAccount,
    accountUseId: _useAccount,
  );

  Future<void> _save() => _persist(close: true);

  /// Ctrl+S: the same write, the dialog stays open and a toast confirms.
  Future<void> _saveStay() => _persist(close: false);

  late final Map<ShortcutActivator, VoidCallback> _keys = {
    primaryActivator(LogicalKeyboardKey.keyS): _saveStay,
    primaryActivator(LogicalKeyboardKey.enter): _save,
    primaryActivator(LogicalKeyboardKey.numpadEnter): _save,
  };

  /// Saves the form; true when it was written. [quiet] = no "Saved" toast
  /// (Duplicate shows its own).
  Future<bool> _persist({required bool close, bool quiet = false}) async {
    if (!_form.currentState!.validate()) return false;
    final navigator = Navigator.of(context);
    final overlay = rootOverlayOf(context);
    final service = ref.read(budgetServiceProvider);
    final history = ref.read(undoHistoryProvider.notifier);
    try {
      final result = await service.saveCategoryMovingTransactions(
        _input(_parentId),
      );
      final saved = result.id;
      _savedId = saved;
      final moved = result.moved;
      if (moved != null) {
        // Its transactions followed the new account: one Undo puts them back
        // (the category itself keeps the new account).
        offerUndo(
          overlay,
          history,
          'Moved ${moved.count} transaction${moved.count == 1 ? '' : 's'} '
          'to the new account',
          () => service.undoAccountMove(moved),
        );
      }
      if (close) {
        navigator.pop(saved);
      } else if (moved == null && !quiet) {
        showInfoToast(overlay, 'Saved');
      }
      return true;
    } on BudgetCycleException catch (e) {
      setState(() => _error = e.message);
    } on BudgetGroupException catch (e) {
      await _offerMove(service, e, navigator);
    } on InvalidNumberException catch (e) {
      setState(() => _error = e.text);
    } on InvalidNameException catch (e) {
      setState(() => _error = e.message);
    }
    return false;
  }

  /// Saves this category (a new one is created first), copies its settings
  /// (not its transactions or sub-categories) and opens the copy in place of
  /// this dialog; Undo deletes the copy.
  Future<void> _duplicate() async {
    final overlay = rootOverlayOf(context);
    final navigator = Navigator.of(context);
    final db = ref.read(databaseProvider);
    final service = ref.read(budgetServiceProvider);
    final history = ref.read(undoHistoryProvider.notifier);
    if (!await _persist(close: false, quiet: true)) return;
    final sourceId = _savedId;
    if (sourceId == null) return;
    final copyId = await service.duplicateCategory(sourceId);
    if (copyId == null) return;
    offerUndo(
      overlay,
      history,
      'Duplicated category',
      () => service.deleteCategory(copyId),
    );
    final copy = await (db.select(
      db.budgetCategoriesTable,
    )..where((t) => t.id.equals(copyId))).getSingleOrNull();
    navigator.pop(sourceId);
    if (copy != null && navigator.mounted) {
      unawaited(BudgetCategoryDialog.show(navigator.context, existing: copy));
    }
  }

  /// The chosen parent already holds transactions: offer to move them into
  /// this category (it becomes their new home) and then nest it.
  Future<void> _offerMove(
    BudgetService service,
    BudgetGroupException e,
    NavigatorState navigator,
  ) async {
    final parent = ref
        .read(budgetCategoriesProvider)
        .value
        ?.where((c) => c.id == e.categoryId)
        .firstOrNull;
    final ok = await showStackedDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Move transactions?'),
        content: Text(
          '"${parent?.name ?? 'That category'}" has transactions, and only '
          'categories without sub-categories can hold them. Move them into '
          '"${_name.text.trim()}"?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('confirm-move-transactions'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Move'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final id = await service.saveCategory(_input(null));
    await service.moveTransactions(e.categoryId, id);
    await service.saveCategory(
      CategoryInput(
        id: id,
        name: _name.text,
        isIncome: _isIncome,
        oneTime: _oneTime,
        unit: _unit,
        endDate: _end,
        price: _unit == BudgetUnit.percentPerMonth
            ? null
            : parseBudgetNumber(_price.text),
        percent: _unit == BudgetUnit.percentPerMonth
            ? parseBudgetNumber(_percent.text)
            : null,
        frequencyMonths: parseBudgetNumber(_frequency.text),
        unitsPerMonth: parseBudgetNumber(_units.text),
        parentId: _parentId,
        countPercentOfId: _percentOfId,
        accountCountId: _countAccount,
        accountUseId: _useAccount,
      ),
    );
    navigator.pop(id);
  }

  /// Deletes this category (sub-categories become top level, its transactions
  /// stay without a category) and offers Undo.
  Future<void> _delete() async {
    final c = widget.existing!;
    final overlay = rootOverlayOf(context);
    final navigator = Navigator.of(context);
    final service = ref.read(budgetServiceProvider);
    final history = ref.read(undoHistoryProvider.notifier);
    final undo = await service.deleteCategory(c.id);
    if (undo == null) return;
    navigator.pop();
    offerUndo(
      overlay,
      history,
      'Deleted "${c.name}"',
      () => service.undoDeleteCategory(undo),
    );
  }

  /// Adds a sub-category: the picker lists every category that is not above
  /// this one (a pick is moved under it) and can create a new one.
  Future<void> _addSub(List<BudgetCategory> cats) async {
    // A new category is saved first (it needs an id to hold children).
    if (widget.existing == null && _savedId == null) {
      if (!await _persist(close: false, quiet: true)) return;
      if (!mounted) return;
    }
    final id = widget.existing?.id ?? _savedId;
    if (id == null) return;
    // Never offer this category or anything above it (that would be a loop).
    final above = <String>{id};
    var p = _parentId;
    final byId = {for (final c in cats) c.id: c};
    while (p != null && above.add(p)) {
      p = byId[p]?.parentId;
    }
    final picked = await pickBudgetCategory(
      context,
      leavesOnly: false,
      excludeIds: above,
      allowCreate: true,
    );
    if (picked == null || !mounted) return;
    try {
      await ref.read(budgetServiceProvider).moveCategory(picked, id);
      if (mounted) setState(() => _error = null);
    } on BudgetCycleException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on BudgetGroupException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  /// Sets, changes or clears the parent through the searchable picker. The
  /// category itself and everything below it are not offered (no loops).
  Future<void> _pickParent(List<BudgetCategory> cats) async {
    final below = <String>{?widget.existing?.id};
    var grew = true;
    while (grew) {
      grew = false;
      for (final c in cats) {
        if (c.parentId != null &&
            below.contains(c.parentId) &&
            below.add(c.id)) {
          grew = true;
        }
      }
    }
    final picked = await pickBudgetCategory(
      context,
      leavesOnly: false,
      excludeIds: below,
      allowNone: true,
      allowCreate: true,
    );
    if (picked == null || !mounted) return;
    setState(() => _parentId = picked == kPickedNoCategory ? null : picked);
  }

  /// A titled block with a `+` (or edit) button on the right whose [rows] are
  /// separate bordered blocks: the shared look of "Parent category" and
  /// "Sub-categories".
  Widget _linkedBlock(
    BuildContext context, {
    required String title,
    required Key addKey,
    required String addTooltip,
    required IconData addIcon,
    required VoidCallback onAdd,
    required List<Widget> rows,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          IconButton(
            key: addKey,
            tooltip: addTooltip,
            icon: Icon(addIcon),
            onPressed: onAdd,
          ),
        ],
      ),
      ...rows,
    ],
  );

  Widget _blockRow({
    required Key key,
    required String title,
    required String? subtitle,
    required VoidCallback onTap,
    Widget? trailing,
  }) => SectionBlock(
    key: key,
    padding: EdgeInsets.zero,
    margin: const EdgeInsets.only(bottom: 8),
    child: InkWell(
      borderRadius: BorderRadius.circular(GlassTheme.radiusControl),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
                  if (subtitle != null)
                    Text(
                      subtitle,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    ),
  );

  /// The settings column, and for an existing category its transactions: to the
  /// right of it on a wide window (same height, each scrolling on its own), below
  /// it on a narrow one.
  Widget _layout(BuildContext context, List<Widget> fields) {
    final id = widget.existing?.id;
    if (id == null) return _dialogBody(fields);
    final size = MediaQuery.sizeOf(context);
    if (size.width < 1100) {
      return _dialogBody([
        ...fields,
        _gap,
        CategoryTransactionsPanel(categoryId: id, scrollable: false),
      ]);
    }
    return SizedBox(
      height: (size.height - 220).clamp(420.0, 760.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _dialogBody(fields),
          const SizedBox(width: 16),
          SizedBox(
            width: 420,
            child: CategoryTransactionsPanel(categoryId: id),
          ),
        ],
      ),
    );
  }

  Future<void> _pickEnd() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _end == null ? now : budgetLocalDay(_end!),
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 30),
    );
    if (picked != null) setState(() => _end = budgetNoonUtc(picked));
  }

  @override
  Widget build(BuildContext context) {
    final cats = ref.watch(budgetCategoriesProvider).value ?? const [];
    final accounts = ref.watch(budgetAccountsProvider).value ?? const [];
    // A new category counts as saved once Ctrl+S / "add a sub-category" wrote it.
    final id = widget.existing?.id ?? _savedId;
    final isGroup = id != null && cats.any((c) => c.parentId == id);
    final byId = {for (final c in cats) c.id: c};
    final percent = _unit == BudgetUnit.percentPerMonth;

    String? optionalNumber(String? v) {
      if ((v ?? '').trim().isEmpty) return null;
      return parseBudgetNumber(v!) == null ? 'Enter a number' : null;
    }

    DropdownMenuItem<String?> noneItem(String text) =>
        DropdownMenuItem<String?>(value: null, child: Text(text));

    // An unsaved category has no children (a null id would match every
    // top-level category, whose parentId is null too).
    final children = [
      if (id != null)
        for (final c in cats)
          if (c.parentId == id) c,
    ]..sort((a, b) => compareIgnoringEmoji(a.name, b.name));
    // Account to count / use: directly under the price and units fields.
    final accountFields = <Widget>[
      _gap,
      DropdownButtonFormField<String?>(
        key: const ValueKey('category-account-count'),
        initialValue: accounts.any((a) => a.id == _countAccount)
            ? _countAccount
            : null,
        isExpanded: true,
        dropdownColor: context.glass.fillDialog,
        decoration: const InputDecoration(
          labelText: 'Account to count',
          helperText: 'The currency this category is counted in',
        ),
        items: [
          noneItem('— none —'),
          for (final a in accounts)
            DropdownMenuItem<String?>(
              value: a.id,
              child: Row(
                children: [
                  AccountIcon(icon: a.icon, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${a.name} (${a.currency})',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
        ],
        onChanged: (v) => setState(() => _countAccount = v),
      ),
      _gap,
      DropdownButtonFormField<String?>(
        key: const ValueKey('category-account-use'),
        initialValue: accounts.any((a) => a.id == _useAccount)
            ? _useAccount
            : null,
        isExpanded: true,
        dropdownColor: context.glass.fillDialog,
        decoration: const InputDecoration(
          labelText: 'Account to use',
          helperText: 'The account the money actually moves through',
        ),
        items: [
          noneItem('— none —'),
          for (final a in accounts)
            DropdownMenuItem<String?>(
              value: a.id,
              child: Row(
                children: [
                  AccountIcon(icon: a.icon, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '${a.name} (${a.currency})',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
        ],
        onChanged: (v) => setState(() => _useAccount = v),
      ),
    ];
    return CallbackShortcuts(bindings: _keys, child: AlertDialog(
      title: Row(
        children: [
          Expanded(
            child: Text(
              widget.existing == null ? 'New category' : 'Edit category',
            ),
          ),
          // Phone: an icon here so the actions row does not overflow.
          if (usePhoneLayout(context))
            IconButton(
              key: const ValueKey('category-duplicate'),
              tooltip: 'Duplicate',
              icon: const Icon(Icons.copy_rounded),
              onPressed: _duplicate,
            ),
          if (widget.existing != null)
            IconButton(
              key: const ValueKey('category-delete'),
              tooltip: 'Delete',
              color: Theme.of(context).colorScheme.error,
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: _delete,
            ),
        ],
      ),
      content: Form(
        key: _form,
        child: _layout(context, [
          ..._sec(context, 'Category', [
          TextFormField(
            key: const ValueKey('category-name'),
            controller: _name,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'Name',
              helperText: 'Tip: put the currency first, e.g. "(TL) Groceries"',
              // The category's icon is an emoji at the start of its name.
              suffixIcon: EmojiPickerButton(controller: _name),
            ),
            validator: (v) =>
                nameFieldError(v, required: 'Name is required'),
            onFieldSubmitted: (_) => _save(),
          ),
          if (isGroup) ...[
            _gap,
            const Text(
              key: ValueKey('category-group-note'),
              'This is a group: its fact is the sum of its sub-categories. '
              'Plan: values entered here replace the sub-categories\' plans; '
              'leave them empty to sum the sub-categories.',
            ),
          ],
          _gap,
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: GlassPillSelector<bool>(
                  label: 'Type',
                  options: const {false: 'Expense', true: 'Income'},
                  // Icons only: the red arrow out, the green arrow in (as on the
                  // Categories rows); hover / long-press names them.
                  icons: {
                    false: Icon(
                      Icons.north_east,
                      size: 20,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    true: const Icon(
                      Icons.south_west,
                      size: 20,
                      color: Colors.green,
                    ),
                  },
                  value: _isIncome,
                  onChanged: (v) => setState(() => _isIncome = v),
                ),
              ),
              // Only the switch itself toggles (a whole-row tile was too easy
              // to hit by accident). A group uses it for its own plan.
              ...[
                const SizedBox(width: 12),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      'One-time',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    Switch(
                      key: const ValueKey('category-one-time'),
                      value: _oneTime,
                      onChanged: (v) => setState(() => _oneTime = v),
                    ),
                  ],
                ),
              ],
            ],
          ),
          ]),
          // A group shows the same fields: values entered there make its own
          // plan, which replaces its sub-categories' plans.
          ...[
            ..._sec(context, 'Amount', [
            _gap,
            GlassPillSelector<BudgetUnit>(
              label: 'Unit of measure',
              options: const {
                BudgetUnit.piece: 'Piece',
                BudgetUnit.kilogram: 'Kg / liter',
                BudgetUnit.month: 'Month',
                BudgetUnit.percentPerMonth: '% per month',
              },
              value: _unit,
              onChanged: (v) => setState(() => _unit = v),
            ),
            _gap,
            // Price (or the percent), units per month and the frequency share one
            // row, equal height: the hint lives under the row, not under one field.
            _fieldRow(
              context,
              [
                percent
                    ? TextFormField(
                        key: const ValueKey('category-percent'),
                        controller: _percent,
                        decoration: const InputDecoration(labelText: 'Percent'),
                        validator: optionalNumber,
                      )
                    : TextFormField(
                        key: const ValueKey('category-price'),
                        controller: _price,
                        decoration: InputDecoration(
                          labelText: 'Price per unit',
                          helperText: isGroup
                              ? 'Empty: the average of the sub-categories\' prices'
                              : null,
                        ),
                        validator: optionalNumber,
                      ),
                TextFormField(
                  key: const ValueKey('category-units'),
                  controller: _units,
                  decoration: const InputDecoration(
                    labelText: 'Units per month',
                  ),
                  validator: optionalNumber,
                ),
                TextFormField(
                  key: const ValueKey('category-frequency'),
                  controller: _frequency,
                  decoration: const InputDecoration(
                    labelText: 'Every N months',
                  ),
                  validator: optionalNumber,
                ),
              ],
              flex: const [3, 3, 2],
              gap: 10,
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6, left: 4),
              child: Text(
                percent
                    ? 'Frequency: 1 = monthly, 12 = yearly'
                    : 'Price: the expected one, even if it varies. '
                          'Frequency: 1 = monthly, 12 = yearly.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            if (percent) ...[
              _gap,
              // The category the percent is taken from.
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const ValueKey('category-percent-of'),
                  icon: const Icon(Icons.percent),
                  label: Text(
                    _percentOfId == null
                        ? 'Take the percent of…'
                        : 'of: ${byId[_percentOfId]?.name ?? '?'}',
                    overflow: TextOverflow.ellipsis,
                  ),
                  onPressed: () async {
                    final picked = await pickBudgetCategory(
                      context,
                      excludeId: id,
                    );
                    if (picked != null) {
                      setState(() => _percentOfId = picked);
                    }
                  },
                ),
              ),
              // What the source holds: its price × units, every N months and
              // end date, so the percent can be judged here.
              if (byId[_percentOfId] case final src?)
                if (categoryLine(src, percentOf: percentSourceOf(src, byId))
                    case final line?)
                  Padding(
                    key: const ValueKey('category-percent-of-line'),
                    padding: const EdgeInsets.only(top: 4, left: 4),
                    child: Text(
                      line,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
            ],
            ]),
            ..._sec(context, 'Accounts', accountFields),
            ..._sec(context, 'Schedule', [
            _gap,
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const ValueKey('category-end-date'),
                    icon: const Icon(Icons.event),
                    label: Text(
                      _end == null
                          ? 'No end date'
                          : 'Ends ${budgetDate(_end!)}',
                    ),
                    onPressed: _pickEnd,
                  ),
                ),
                if (_end != null)
                  IconButton(
                    tooltip: 'Clear end date',
                    icon: const Icon(Icons.clear),
                    onPressed: () => setState(() => _end = null),
                  ),
              ],
            ),
            ]),
          ],
          _gap,
          // Parent category: same block style as the sub-categories below. The
          // searchable picker never offers the category itself or anything
          // below it, so a loop cannot be made.
          KeyedSubtree(
            key: const ValueKey('category-parent'),
            child: _linkedBlock(
              context,
              title: 'Parent category',
              addKey: const ValueKey('category-parent-add'),
              addTooltip: _parentId != null && byId.containsKey(_parentId)
                  ? 'Change the parent'
                  : 'Set a parent',
              addIcon: _parentId != null && byId.containsKey(_parentId)
                  ? Icons.edit_outlined
                  : Icons.add,
              onAdd: () => _pickParent(cats),
              rows: [
                if (_parentId != null && byId.containsKey(_parentId))
                  _blockRow(
                    key: const ValueKey('category-parent-open'),
                    title: byId[_parentId]!.name,
                    subtitle: categoryLine(byId[_parentId]!),
                    onTap: () => BudgetCategoryDialog.show(
                      context,
                      existing: byId[_parentId]!,
                    ),
                    trailing: IconButton(
                      key: const ValueKey('category-parent-clear'),
                      tooltip: 'Make top level',
                      icon: const Icon(Icons.clear),
                      onPressed: () => setState(() => _parentId = null),
                    ),
                  ),
              ],
            ),
          ),
          // Also while creating: the first "+" saves the new category, then
          // sub-categories are picked (or created) under it.
          ...[
            _gap,
            _linkedBlock(
              context,
              title: 'Sub-categories',
              addKey: const ValueKey('category-add-sub'),
              addTooltip: 'Add a sub-category',
              addIcon: Icons.add,
              onAdd: () => _addSub(cats),
              rows: [
                for (final c in children)
                  _blockRow(
                    key: ValueKey('category-sub-${c.id}'),
                    title: c.name,
                    subtitle: categoryLine(
                      c,
                      percentOf: percentSourceOf(c, byId),
                    ),
                    onTap: () =>
                        BudgetCategoryDialog.show(context, existing: c),
                  ),
              ],
            ),
          ],
          if (_error != null) ...[
            _gap,
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ]),
      ),
      actions: [
        if (!usePhoneLayout(context))
          TextButton.icon(
            key: const ValueKey('category-duplicate'),
            onPressed: _duplicate,
            icon: const Icon(Icons.copy_rounded),
            label: const Text('Duplicate'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_savedId),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('category-save'),
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    ));
  }
}

// ---- transactions -----------------------------------------------------------

/// Creates or edits a transaction. In [quick] mode (the "Add transaction"
/// button) the action defaults to the running / last finished one and the
/// quantity to that of the category's previous transaction.
class BudgetTransactionDialog extends ConsumerStatefulWidget {
  const BudgetTransactionDialog({
    super.key,
    this.existing,
    this.initialCategoryId,
    this.initialActionId,
    this.quick = false,
  });

  final BudgetTxItem? existing;
  final String? initialCategoryId;
  final String? initialActionId;
  final bool quick;

  static Future<void> show(
    BuildContext context, {
    BudgetTxItem? existing,
    String? categoryId,
    String? actionId,
    bool quick = false,
  }) => showStackedDialog<void>(
    context: context,
    builder: (_) => BudgetTransactionDialog(
      existing: existing,
      initialCategoryId: categoryId,
      initialActionId: actionId,
      quick: quick,
    ),
  );

  @override
  ConsumerState<BudgetTransactionDialog> createState() =>
      _BudgetTransactionDialogState();
}

class _BudgetTransactionDialogState
    extends ConsumerState<BudgetTransactionDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.row.name);
  late final _quantity = TextEditingController(
    text: budgetNumber(widget.existing?.row.quantity ?? 1),
  );
  late final _price = TextEditingController(
    text: widget.existing == null
        ? ''
        : budgetNumber(widget.existing!.row.unitPrice),
  );
  late final _rateCount = TextEditingController(
    text: _opt(widget.existing?.row.rateCount),
  );
  late final _rateInteract = TextEditingController(
    text: _opt(widget.existing?.row.rateInteract),
  );
  late String? _categoryId =
      widget.existing?.row.categoryId ?? widget.initialCategoryId;
  late String? _actionId =
      widget.existing?.row.actionId ?? widget.initialActionId;
  String? _actionName;
  DateTime? _actionStart;
  bool _actionAllDay = false;
  DateTime? _date;
  String? _error;

  /// Set by Ctrl+S on a NEW transaction: later saves update this row.
  String? _savedId;
  double? _savedRateCount;
  double? _savedRateInteract;

  static String _opt(double? v) => v == null ? '' : budgetNumber(v);

  @override
  void initState() {
    super.initState();
    _actionName = widget.existing?.actionName;
    _date = widget.existing?.date;
    if (widget.existing == null) {
      if (_categoryId != null) _onCategoryChosen(_categoryId!);
      if (widget.quick && _actionId == null) _suggestAction();
      if (_actionId != null) _loadActionName(_actionId!);
    } else if (_actionId != null) {
      _loadActionName(_actionId!);
    }
  }

  @override
  void dispose() {
    for (final c in [_name, _quantity, _price, _rateCount, _rateInteract]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _suggestAction() async {
    final id = await ref.read(budgetServiceProvider).suggestedActionId();
    if (id == null || !mounted || _actionId != null) return;
    setState(() => _actionId = id);
    await _loadActionName(id);
  }

  Future<void> _loadActionName(String id) async {
    final db = ref.read(databaseProvider);
    final row = await (db.select(
      db.actionsTable,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (mounted && _actionId == id) {
      setState(() {
        _actionName = row?.name;
        _actionStart = dateTimeFromDb(row?.startAt);
        _actionAllDay = row?.isAllDay ?? false;
      });
    }
  }

  /// Fills price and quantity from the chosen category (new transactions only).
  /// A field that already holds a number is left as it is.
  Future<void> _onCategoryChosen(String id) async {
    final db = ref.read(databaseProvider);
    final service = ref.read(budgetServiceProvider);
    final cat = await (db.select(
      db.budgetCategoriesTable,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    final last = await service.lastQuantity(id);
    if (!mounted || cat == null) return;
    setState(() {
      _categoryId = id;
      if (_price.text.trim() == _autoPrice && cat.price != null) {
        _autoPrice = budgetNumber(cat.price!);
        _price.text = _autoPrice;
      }
      if (_quantity.text.trim() == _autoQuantity && last != null) {
        _autoQuantity = budgetNumber(last);
        _quantity.text = _autoQuantity;
      }
    });
  }

  /// What the price / quantity field held when this dialog last filled it (the
  /// default at first): a field still showing it was not typed in, so a category
  /// may fill it; a number the user typed is never replaced.
  String _autoPrice = '';
  String _autoQuantity = '1';

  Future<void> _pickCategory() async {
    final id = await pickBudgetCategory(context, allowCreate: true);
    if (id == null || !mounted) return;
    if (widget.existing == null) {
      await _onCategoryChosen(id);
    } else {
      setState(() => _categoryId = id);
    }
  }

  Future<void> _pickAction() async {
    final pick = await ActionPickerDialog.showWithCreate(context);
    if (pick == null || !mounted) return;
    if (pick is ActionPickExisting) {
      final picked = pick.item;
      setState(() {
        _actionId = picked.id;
        _actionName = picked.name;
        _actionStart = picked.startAt;
        _actionAllDay = picked.isAllDay;
      });
      return;
    }
    // 'New action...' / 'New from template...': the editor stacks over this
    // dialog (its form stays as it is); the saved action is linked here.
    ActionDraft? draft;
    if (pick is ActionPickFromTemplate) {
      final service = ref.read(actionServiceProvider);
      final overlay = rootOverlayOf(context);
      final templateId = await TemplatePickerDialog.show(context);
      if (templateId == null || !mounted) return;
      try {
        draft = await service.templateDraft(
          templateId,
          duration: await service.templateDuration(templateId),
        );
      } on StateError catch (e) {
        showInfoToast(overlay, e.message);
        return;
      }
      if (!mounted) return;
    }
    final createdId = await ActionEditorDialog.show(
      context,
      initialDraft: draft,
    );
    if (createdId == null || !mounted) return;
    setState(() => _actionId = createdId);
    await _loadActionName(createdId);
  }

  /// Deletes this transaction (Undo is offered) and closes the dialog.
  Future<void> _delete() async {
    final overlay = rootOverlayOf(context);
    final navigator = Navigator.of(context);
    final service = ref.read(budgetServiceProvider);
    final history = ref.read(undoHistoryProvider.notifier);
    final row = await service.deleteTransaction(widget.existing!.row.id);
    if (row == null) return;
    navigator.pop();
    offerUndo(
      overlay,
      history,
      'Deleted transaction',
      () => service.undoDeleteTransaction(row),
    );
  }

  Future<void> _pickDate() async {
    final now = DateTime.now().toUtc();
    final picked = await showDatePicker(
      context: context,
      initialDate: budgetLocalDay(_date ?? now),
      firstDate: DateTime(now.year - 10),
      lastDate: DateTime(now.year + 10),
    );
    if (picked != null) setState(() => _date = budgetNoonUtc(picked));
  }

  Future<void> _save() async {
    final navigator = Navigator.of(context);
    if (await _write()) navigator.pop();
  }

  /// Ctrl+S: the same write, the dialog stays open and a toast confirms.
  Future<void> _saveStay() async {
    final overlay = rootOverlayOf(context);
    if (!await _write()) return;
    showInfoToast(overlay, 'Saved');
  }

  late final Map<ShortcutActivator, VoidCallback> _keys = {
    primaryActivator(LogicalKeyboardKey.keyS): _saveStay,
    primaryActivator(LogicalKeyboardKey.enter): _save,
    primaryActivator(LogicalKeyboardKey.numpadEnter): _save,
  };

  /// Saves this transaction's edits, copies it (Undo in a toast), closes this
  /// dialog and opens the copy's.
  /// Saves this transaction (a new one is created first), copies it and opens
  /// the copy in place of this dialog.
  Future<void> _duplicate() async {
    final source = widget.existing;
    final overlay = rootOverlayOf(context);
    final navigator = Navigator.of(context);
    final db = ref.read(databaseProvider);
    final service = ref.read(budgetServiceProvider);
    final history = ref.read(undoHistoryProvider.notifier);
    if (!await _write()) return;
    final sourceId = source?.row.id ?? _savedId;
    if (sourceId == null) return;
    // The copy's dialog shows the date/action as this dialog knows them.
    final sourceDate =
        source?.date ??
        (_actionId != null ? _actionStart : _date) ??
        DateTime.now();
    final sourceActionName = source?.actionName ?? _actionName;
    final copyId = await service.duplicateTransaction(sourceId);
    if (copyId == null) return;
    offerUndo(
      overlay,
      history,
      'Duplicated transaction',
      () => service.deleteTransaction(copyId),
    );
    final copy = await (db.select(
      db.budgetTransactionsTable,
    )..where((t) => t.id.equals(copyId))).getSingleOrNull();
    // The navigator this dialog is on outlives it: the copy's dialog opens there.
    navigator.pop();
    if (copy != null && navigator.mounted) {
      unawaited(
        BudgetTransactionDialog.show(
          navigator.context,
          existing: BudgetTxItem(
            row: copy,
            date: copy.actionId == null
                ? (dateTimeFromDb(copy.occurredAt) ?? sourceDate)
                : sourceDate,
            actionName: sourceActionName,
          ),
        ),
      );
    }
  }

  /// Validates and stores the form (insert or update); false when invalid.
  Future<bool> _write() async {
    if (_categoryId == null) {
      setState(() => _error = 'Pick a category');
      return false;
    }
    if (!_form.currentState!.validate()) return false;
    final service = ref.read(budgetServiceProvider);
    final existing = widget.existing?.row;
    final savedId = _savedId;
    final quantity = parseBudgetNumber(_quantity.text) ?? 1;
    final price = parseBudgetNumber(_price.text);
    // Only a rate the user changed counts as "typed" (and moves the account).
    double? typed(TextEditingController c, double? before) {
      final v = parseBudgetNumber(c.text);
      return v != null && v > 0 && v != before ? v : null;
    }

    try {
      final rc = typed(_rateCount, _savedRateCount ?? existing?.rateCount);
      final ri = typed(
        _rateInteract,
        _savedRateInteract ?? existing?.rateInteract,
      );
      // A rate field emptied on a saved transaction = back to the default
      // (re-picked by the service), not "keep the old one".
      bool cleared(TextEditingController c, double? before) =>
          c.text.trim().isEmpty && before != null;
      final resetCount = cleared(
        _rateCount,
        _savedRateCount ?? existing?.rateCount,
      );
      final resetInteract = cleared(
        _rateInteract,
        _savedRateInteract ?? existing?.rateInteract,
      );
      if (existing == null && savedId == null) {
        _savedId = await service.createTransaction(
          categoryId: _categoryId!,
          name: _name.text.trim(),
          actionId: _actionId,
          date: _actionId == null ? _date : null,
          quantity: quantity,
          unitPrice: price,
          rateCount: rc,
          rateInteract: ri,
        );
      } else {
        await service.updateTransaction(
          existing?.id ?? savedId!,
          name: _name.text.trim(),
          categoryId: _categoryId,
          actionId: Value(_actionId),
          date: _actionId == null ? (_date ?? widget.existing?.date) : null,
          quantity: quantity,
          unitPrice: price,
          rateCount: rc,
          rateInteract: ri,
          resetRateCount: resetCount,
          resetRateInteract: resetInteract,
        );
      }
      // The saved rates are the baseline now: an unchanged rate does not move
      // the account again on the next save (a cleared one has none).
      _savedRateCount = resetCount
          ? null
          : parseBudgetNumber(_rateCount.text) ?? _savedRateCount;
      _savedRateInteract = resetInteract
          ? null
          : parseBudgetNumber(_rateInteract.text) ?? _savedRateInteract;
      return true;
    } on BudgetGroupException catch (e) {
      setState(() => _error = e.message);
    } on InvalidNumberException catch (e) {
      setState(() => _error = e.text);
    } on InvalidNameException catch (e) {
      setState(() => _error = e.message);
    }
    return false;
  }

  /// The rates a save without a typed rate would store
  /// ([BudgetService.defaultRate] for this transaction's date), shown in the
  /// preview and under the rate fields. [_defaultsKey] = what they were read
  /// for; a change of category accounts, action or date reads them again.
  double? _defaultCount;
  double? _defaultInteract;
  String? _defaultsKey;
  final DateTime _openedAt = DateTime.now();

  void _refreshDefaults(String? countId, String? useId, List<Object?> rates) {
    final at = _actionId != null
        ? _actionStart
        : (_date ?? widget.existing?.date ?? _openedAt);
    final key = '$countId|$useId|${at?.toIso8601String()}|$rates';
    if (key == _defaultsKey) return;
    _defaultsKey = key;
    final service = ref.read(budgetServiceProvider);
    final self = widget.existing?.row.id ?? _savedId;
    unawaited(() async {
      final c = await service.defaultRate(countId, at, excludeTxId: self);
      final u = await service.defaultRate(useId, at, excludeTxId: self);
      if (!mounted || _defaultsKey != key) return;
      setState(() {
        _defaultCount = c;
        _defaultInteract = u;
      });
    }());
  }

  @override
  Widget build(BuildContext context) {
    final cats = ref.watch(budgetCategoriesProvider).value ?? const [];
    final accounts = ref.watch(budgetAccountsProvider).value ?? const [];
    final cat = cats.where((c) => c.id == _categoryId).firstOrNull;
    final isAmount = cat?.unit == BudgetUnit.percentPerMonth.db;
    final countAccount = accounts
        .where((a) => a.id == cat?.accountCountId)
        .firstOrNull;
    final useAccount = accounts
        .where((a) => a.id == cat?.accountUseId)
        .firstOrNull;
    // The accounts' current rates are part of the key: changing one in the
    // account dialog refreshes the default here.
    _refreshDefaults(countAccount?.id, useAccount?.id, [
      countAccount?.rateToBase,
      useAccount?.rateToBase,
    ]);
    final qty = parseBudgetNumber(_quantity.text) ?? 0;
    final price = parseBudgetNumber(_price.text) ?? 0;

    String? number(String? v) =>
        parseBudgetNumber(v ?? '') == null ? 'Enter a number' : null;
    String? optionalNumber(String? v) =>
        (v ?? '').trim().isEmpty ? null : number(v);
    // A quantity may be negative (a refund) but never 0.
    String? quantityNumber(String? v) {
      final n = parseBudgetNumber(v ?? '');
      if (n == null) return 'Enter a number';
      return n == 0 ? 'Cannot be 0' : null;
    }

    // The same transaction in the three currencies it can be read in, with the
    // rates as typed in the form (else the stored snapshot, else the accounts').
    final base = ref.watch(budgetSettingsProvider).value?.baseCurrency ?? 'EUR';
    TxAmounts? amounts;
    if (cat != null) {
      // The field starts with the stored rate; an emptied one means "back to
      // the default" (that is what a save then stores).
      double? rate(TextEditingController c, double? fallback) {
        final typed = parseBudgetNumber(c.text);
        return typed != null && typed > 0 ? typed : fallback;
      }

      amounts = transactionAmounts(
        BudgetTx(
          id: 'form',
          date: DateTime.now().toUtc(),
          quantity: qty,
          unitPrice: price,
          isIncome: cat.isIncome,
          isAmount: isAmount,
          accountCountId: countAccount?.id,
          accountUseId: useAccount?.id,
          rateCount: rate(
            _rateCount,
            _defaultCount ?? countAccount?.rateToBase,
          ),
          rateInteract: rate(
            _rateInteract,
            _defaultInteract ?? useAccount?.rateToBase,
          ),
        ),
        {for (final a in accounts) a.id: budgetAcctFromRow(a)},
      );
    }
    // The label is an icon (hover / tap names it), then the account's picture.
    Widget amountLine(Widget? icon, TxValue value, double? v, String cur) =>
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            children: [
              TxValueIcon(value, size: 20),
              const SizedBox(width: 8),
              if (icon != null) ...[icon, const SizedBox(width: 6)],
              Flexible(
                child: Text(
                  '${v == null ? '—' : budgetMoney(v, sign: true)} $cur'.trim(),
                ),
              ),
            ],
          ),
        );

    return CallbackShortcuts(bindings: _keys, child: AlertDialog(
      title: Row(
        children: [
          Expanded(
            child: Text(
              widget.existing != null
                  ? 'Edit transaction'
                  : widget.quick
                  ? 'Add transaction'
                  : 'New transaction',
            ),
          ),
          // Phone: Duplicate is an icon here so the actions row does not overflow.
          // A new transaction too: Duplicate saves it first.
          if (usePhoneLayout(context))
            IconButton(
              key: const ValueKey('tx-duplicate'),
              tooltip: 'Duplicate',
              icon: const Icon(Icons.copy_rounded),
              onPressed: _duplicate,
            ),
          if (widget.existing != null)
            IconButton(
              key: const ValueKey('tx-delete'),
              tooltip: 'Delete',
              color: Theme.of(context).colorScheme.error,
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: _delete,
            ),
        ],
      ),
      content: Form(
        key: _form,
        child: _dialogBody([
          ..._sec(context, 'Category & action', [
          // Category: open it, change it, or clear it (a transaction needs one,
          // so Save asks for another) - the same three controls as the action.
          Row(
            children: [
              const ParamIcon(Param.categories, size: 18, tooltip: false),
              const SizedBox(width: 8),
              Expanded(
                child: cat == null
                    ? const Text('No category')
                    : TextButton(
                        key: const ValueKey('tx-open-category'),
                        style: TextButton.styleFrom(
                          alignment: Alignment.centerLeft,
                        ),
                        onPressed: () => openBudgetCategoryById(
                          context,
                          ref,
                          cat.id,
                        ),
                        child: Text(
                          cat.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
              ),
              TextButton(
                key: const ValueKey('tx-category'),
                onPressed: _pickCategory,
                child: Text(cat == null ? 'Pick a category' : 'Change'),
              ),
              if (cat != null)
                IconButton(
                  key: const ValueKey('tx-clear-category'),
                  tooltip: 'Clear the category',
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => _categoryId = null),
                ),
            ],
          ),
          _gap,
          Row(
            children: [
              Expanded(
                child: _actionId == null
                    ? const Text('No action linked')
                    : TextButton.icon(
                        key: const ValueKey('tx-open-action'),
                        icon: const Icon(Icons.bolt_outlined),
                        label: Text(
                          _actionName ?? 'Action',
                          overflow: TextOverflow.ellipsis,
                        ),
                        onPressed: () =>
                            openActionById(context, ref, _actionId!),
                      ),
              ),
              TextButton(
                key: const ValueKey('tx-change-action'),
                onPressed: _pickAction,
                child: Text(_actionId == null ? 'Link action' : 'Change'),
              ),
              if (_actionId != null)
                IconButton(
                  key: const ValueKey('tx-clear-action'),
                  tooltip: 'Remove link',
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() {
                    _actionId = null;
                    _actionName = null;
                  }),
                ),
            ],
          ),
          if (_actionId == null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('tx-date'),
                icon: const Icon(Icons.event),
                label: Text(
                  'Date: ${budgetDate(_date ?? DateTime.now().toUtc())}',
                ),
                onPressed: _pickDate,
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Text(
                _actionStart == null
                    ? 'The date follows the action.'
                    : 'Action: ${formatUtcDateTime(_actionStart!, includeTime: !_actionAllDay)}',
                key: const ValueKey('tx-action-date'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ]),
          ..._sec(context, 'Amount', [
          _gap,
          TextFormField(
            key: const ValueKey('tx-name'),
            controller: _name,
            decoration: const InputDecoration(labelText: 'Name (optional)'),
            onChanged: (_) => setState(() {}),
          ),
          // An empty name can take the category's name in one tap.
          if (_name.text.trim().isEmpty && cat != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('tx-name-from-category'),
                icon: const Icon(Icons.subdirectory_arrow_left, size: 16),
                label: Text('Use "${cat.name}" as the name'),
                onPressed: () => setState(() => _name.text = cat.name),
              ),
            ),
          _gap,
          _fieldRow(
            context,
            [
              TextFormField(
                key: const ValueKey('tx-quantity'),
                controller: _quantity,
                autofocus: widget.quick,
                decoration: InputDecoration(
                  labelText: isAmount ? 'Amount' : 'Quantity',
                ),
                validator: quantityNumber,
                onChanged: (_) => setState(() {}),
                onFieldSubmitted: (_) => _save(),
              ),
              if (!isAmount)
                TextFormField(
                  key: const ValueKey('tx-price'),
                  controller: _price,
                  decoration: const InputDecoration(
                    labelText: 'Price per unit',
                  ),
                  validator: optionalNumber,
                  onChanged: (_) => setState(() {}),
                  onFieldSubmitted: (_) => _save(),
                ),
            ],
          ),
          if (cat != null && amounts != null) ...[
            _gap,
            IncomeExpenseIcon(cat.isIncome, size: 22),
            amountLine(
              countAccount == null
                  ? null
                  : AccountIcon(icon: countAccount.icon, size: 20),
              TxValue.counting,
              amounts.count,
              countAccount?.currency ?? '',
            ),
            if (useAccount != null)
              amountLine(
                AccountIcon(icon: useAccount.icon, size: 20),
                TxValue.interactional,
                amounts.interact,
                useAccount.currency,
              ),
            amountLine(null, TxValue.main, amounts.base, base),
          ],
          ]),
          if (countAccount != null || useAccount != null)
            ..._sec(context, 'Rates', [
              _gap,
              _fieldRow(context, [
                TextFormField(
                  key: const ValueKey('tx-rate-count'),
                  controller: _rateCount,
                  decoration: InputDecoration(
                    labelText: 'Rate (count)',
                    helperText: countAccount == null
                        ? null
                        : 'default ${budgetNumber(_defaultCount ?? countAccount.rateToBase)}',
                  ),
                  validator: optionalNumber,
                  onChanged: (_) => setState(() {}),
                  onFieldSubmitted: (_) => _save(),
                ),
                TextFormField(
                  key: const ValueKey('tx-rate-interact'),
                  controller: _rateInteract,
                  decoration: InputDecoration(
                    labelText: 'Rate (use)',
                    helperText: useAccount == null
                        ? null
                        : 'default ${budgetNumber(_defaultInteract ?? useAccount.rateToBase)}',
                  ),
                  validator: optionalNumber,
                  onChanged: (_) => setState(() {}),
                  onFieldSubmitted: (_) => _save(),
                ),
              ]),
            ]),
          if (_error != null) ...[
            _gap,
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ]),
      ),
      actions: [
        if (!usePhoneLayout(context))
          TextButton.icon(
            key: const ValueKey('tx-duplicate'),
            onPressed: _duplicate,
            icon: const Icon(Icons.copy_rounded),
            label: const Text('Duplicate'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('tx-save'),
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    ));
  }
}

// ---- settings ---------------------------------------------------------------

class BudgetSettingsDialog extends ConsumerStatefulWidget {
  const BudgetSettingsDialog({super.key, required this.initial});

  final BudgetSettings initial;

  static Future<void> show(BuildContext context, BudgetSettings initial) =>
      showStackedDialog<void>(
        context: context,
        builder: (_) => BudgetSettingsDialog(initial: initial),
      );

  @override
  ConsumerState<BudgetSettingsDialog> createState() =>
      _BudgetSettingsDialogState();
}

class _BudgetSettingsDialogState extends ConsumerState<BudgetSettingsDialog> {
  final _form = GlobalKey<FormState>();
  late final _base = TextEditingController(text: widget.initial.baseCurrency);
  late final _months = TextEditingController(
    text: '${widget.initial.periodMonths}',
  );
  late final _tolerance = TextEditingController(
    text: budgetNumber(widget.initial.tolerance),
  );
  late bool _showUrgency = widget.initial.showUrgency;

  @override
  void dispose() {
    _base.dispose();
    _months.dispose();
    _tolerance.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final navigator = Navigator.of(context);
    await ref
        .read(budgetServiceProvider)
        .saveSettings(
          BudgetSettings(
            baseCurrency: _base.text,
            periodMonths: int.parse(_months.text.trim()),
            tolerance: parseBudgetNumber(_tolerance.text)!,
            showUrgency: _showUrgency,
          ),
        );
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Budget settings'),
      content: Form(
        key: _form,
        child: _dialogBody([
          ..._sec(context, 'Currency & period', [
          TextFormField(
            key: const ValueKey('settings-base'),
            controller: _base,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(
              labelText: 'Main currency',
              helperText:
                  'All totals are shown in it; account rates are per 1 unit',
              helperMaxLines: 2,
            ),
            validator: nameFieldError,
          ),
          _gap,
          TextFormField(
            key: const ValueKey('settings-months'),
            controller: _months,
            decoration: const InputDecoration(
              labelText: 'Period length (months)',
            ),
            validator: (v) {
              final n = int.tryParse((v ?? '').trim());
              return n == null || n < 1 ? 'A whole number, at least 1' : null;
            },
          ),
          _gap,
          TextFormField(
            key: const ValueKey('settings-tolerance'),
            controller: _tolerance,
            decoration: const InputDecoration(
              labelText: 'Tolerance (main currency)',
              helperText: 'Plan and fact this close count as "on plan"',
            ),
            validator: (v) {
              final n = parseBudgetNumber(v ?? '');
              return n == null || n < 0 ? 'A number, 0 or more' : null;
            },
            onFieldSubmitted: (_) => _save(),
          ),
          ]),
          ..._sec(context, 'Display', [
            _gap,
            // The block's decoration sits between the dialog's Material and
            // the tile: its own transparent Material keeps the ink visible.
            Material(
              type: MaterialType.transparency,
              child: SwitchListTile(
                key: const ValueKey('settings-show-urgency'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Show urgency colours and values'),
                subtitle: const Text('On categories and transactions'),
                value: _showUrgency,
                onChanged: (v) => setState(() => _showUrgency = v),
              ),
            ),
          ]),
        ]),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('settings-save'),
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
