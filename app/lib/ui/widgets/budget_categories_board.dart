import 'app_search_field.dart';
import '../search_targets.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateController;

import '../../data/database.dart';
import '../../domain/budget_category_view.dart';
import '../../domain/budget_rules.dart' show wouldCreateParentCycle;
import '../../domain/budget_service.dart';
import '../budget_category_rows.dart';
import '../budget_providers.dart';
import '../device_prefs.dart';
import '../dialog_stack.dart';
import '../layout.dart';
import '../saved_view_hooks.dart';
import '../saved_views_bar.dart';
import '../theme/glass_theme.dart';
import '../undo.dart';
import '../urgency_colors.dart';
import 'account_icon.dart';
import 'app_toast.dart';
import 'glass.dart';
import 'param_icons.dart';
import 'sort_chips.dart';
import 'sort_icons.dart';

/// Counts row builds (tests assert that an unchanged snapshot rebuilds none).
class CategoryPerfCounters {
  static int rowBuilds = 0;

  static void reset() => rowBuilds = 0;
}

const double _kWideRow = 62;
const double _kPhoneRow = 82; // two description rows + the bar

/// Device-local: the phone's Sort / search / Flat toolbar is hidden.
const kCategoriesToolbarHiddenPref = 'categories_toolbar_hidden';
const double _kPlanW = 104;
const double _kFactW = 104;
const double _kUrgencyW = 70;

/// The Categories tab: ONE glass board (search, sort levels, a Flat switch, then
/// the rows). Rows are plain, fixed height, a handful of widgets each; the data
/// comes ready-made from [budgetCategoryRowsProvider] and a row skips its
/// rebuild when its own numbers did not change.
class BudgetCategoriesBoard extends ConsumerStatefulWidget {
  const BudgetCategoriesBoard({super.key, required this.onOpen});

  final void Function(BudgetCategory category) onOpen;

  @override
  ConsumerState<BudgetCategoriesBoard> createState() =>
      _BudgetCategoriesBoardState();
}

class _BudgetCategoriesBoardState extends ConsumerState<BudgetCategoriesBoard>
    with SearchTargetState<BudgetCategoriesBoard> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    registerSearchTarget();
  }

  // Ctrl+F: focus the search field and select its text.
  @override
  void openSearch() => focusSearchField(_searchFocus, _search);
  Timer? _debounce;

  /// The row widgets of the last build, by category id: an unchanged row is
  /// handed back as the identical instance.
  final _rowCache = <String, _CategoryBoardRow>{};

  _CategoryBoardRow _rowFor(
    CategoryRowView vm,
    bool phone,
    bool showUrgency,
    String currency,
  ) {
    final old = _rowCache[vm.id];
    if (old != null &&
        old.phone == phone &&
        old.showUrgency == showUrgency &&
        old.currency == currency &&
        old.vm == vm) {
      return old;
    }
    return _rowCache[vm.id] = _CategoryBoardRow(
      key: ValueKey(vm.id),
      vm: vm,
      phone: phone,
      showUrgency: showUrgency,
      currency: currency,
      onOpen: widget.onOpen,
      onToggle: _toggle,
      canDrop: _canDrop,
      onDrop: _drop,
      onDragging: _setDragging,
    );
  }

  // ---- drag and drop: put a category (with its sub-categories) under another

  /// The category being dragged (the top-level strip shows meanwhile).
  String? _draggingId;

  void _setDragging(String? id) {
    if (mounted && _draggingId != id) setState(() => _draggingId = id);
  }

  List<BudgetCategory> get _cats =>
      ref.read(budgetCategoriesProvider).value ?? const <BudgetCategory>[];

  /// [dragged] may go under [target] (null = top level): not onto itself, not
  /// where it already is, never under its own sub-categories.
  bool _canDrop(String dragged, String? target) {
    final cats = _cats;
    final me = cats.where((c) => c.id == dragged).firstOrNull;
    if (me == null || dragged == target || me.parentId == target) return false;
    if (target == null) return true;
    final parentOf = {for (final c in cats) c.id: c.parentId};
    return !wouldCreateParentCycle(parentOf, dragged, target);
  }

  Future<void> _drop(String dragged, String? target) async {
    _setDragging(null);
    if (!_canDrop(dragged, target)) return;
    final overlay = rootOverlayOf(context);
    final service = ref.read(budgetServiceProvider);
    final history = ref.read(undoHistoryProvider.notifier);
    final cats = _cats;
    String name(String? id) =>
        cats.where((c) => c.id == id).firstOrNull?.name ?? 'top level';
    CategoryMoveUndo? undo;
    try {
      undo = await service.moveCategoryUndoable(dragged, target);
    } on BudgetCycleException catch (e) {
      showInfoToast(overlay, e.message);
      return;
    } on BudgetGroupException catch (e) {
      // The target holds transactions: like the category dialog, offer to
      // move them into the dragged category (it must be a leaf).
      if (!mounted) return;
      final hasChildren = cats.any((c) => c.parentId == dragged);
      if (hasChildren) {
        showInfoToast(
          overlay,
          '"${name(target)}" has transactions and "${name(dragged)}" has '
          'sub-categories: move the transactions into a sub-category first.',
        );
        return;
      }
      final ok = await showStackedDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Move transactions?'),
          content: Text(
            '"${name(e.categoryId)}" has transactions, and only categories '
            'without sub-categories can hold them. Move them into '
            '"${name(dragged)}"?',
          ),
          actions: [
            TextButton(
              key: const ValueKey('cat-drop-cancel'),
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
      try {
        undo = await service.moveCategoryUndoable(
          dragged,
          target,
          moveParentTransactions: true,
        );
      } on Exception catch (e) {
        showInfoToast(overlay, '$e');
        return;
      }
    }
    // The new parent opens, so the moved category stays in view.
    if (target != null && mounted) {
      final n = ref.read(budgetCategoryCollapsedProvider.notifier);
      if (n.state.contains(target)) n.state = {...n.state}..remove(target);
    }
    final done = undo;
    offerUndo(
      overlay,
      history,
      target == null
          ? 'Moved "${name(dragged)}" to the top level'
          : 'Moved "${name(dragged)}" under "${name(target)}"',
      () => service.undoCategoryMove(done),
    );
  }

  @override
  void dispose() {
    unregisterSearchTarget();
    _debounce?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onSearch(String text) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 150), () {
      if (mounted) {
        ref.read(budgetCategoryQueryProvider.notifier).state = text.trim();
      }
    });
  }

  /// While searching, folding goes to its own set (each search starts open).
  StateController<Set<String>> _foldedSet() =>
      ref.read(budgetCategoryQueryProvider).trim().isEmpty
      ? ref.read(budgetCategoryCollapsedProvider.notifier)
      : ref.read(budgetCategorySearchCollapsedProvider.notifier);

  void _toggle(String id) {
    final n = _foldedSet();
    final next = {...n.state};
    if (!next.remove(id)) next.add(id);
    n.state = next;
  }

  Widget _sortRow() {
    final sort = ref.watch(budgetCategorySortProvider);
    final flat = ref.watch(budgetCategoryFlatProvider);
    final used = {for (final k in sort) k.field};
    void set(List<CategorySortKey> v) =>
        ref.read(budgetCategorySortProvider.notifier).state = v;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: SortChipsRow(
            keyPrefix: 'cat-sort',
            chips: [
              for (final k in sort)
                SortChipData(
                  k.field.name,
                  k.field.label,
                  ascending: k.ascending,
                  icon: sortFieldIcon(k.field),
                ),
            ],
            addOptions: [
              for (final f in CategorySortField.values)
                if (!used.contains(f) &&
                    (f != CategorySortField.urgency ||
                        ref.watch(budgetShowUrgencyProvider)))
                  (f.name, f.label, sortFieldIcon(f)),
            ],
            onToggle: (i) => set([
              for (var j = 0; j < sort.length; j++)
                if (j == i) sort[j].toggled() else sort[j],
            ]),
            onRemove: (i) => set([...sort]..removeAt(i)),
            onMove: (from, to) {
              if (from == to) return;
              final list = [...sort];
              list.insert(to, list.removeAt(from));
              set(list);
            },
            // Name starts A-Z; Plan, Fact and Urgency start biggest first.
            onAdd: (id) {
              final f = CategorySortField.values.byName(id);
              set([
                ...sort,
                CategorySortKey(f, ascending: f == CategorySortField.name),
              ]);
            },
          ),
        ),
        const SizedBox(width: 8),
        _levelButtons(flat),
        const SizedBox(width: 4),
        FilterChip(
          key: const ValueKey('cat-flat'),
          visualDensity: VisualDensity.compact,
          label: const Text('Flat'),
          tooltip: 'Only categories that hold transactions, without groups',
          selected: flat,
          onSelected: (v) =>
              ref.read(budgetCategoryFlatProvider.notifier).state = v,
        ),
      ],
    );
  }

  /// Opens or folds the whole hierarchy: everything, only the parents (level
  /// 1) or 2-4 levels. Off in Flat mode; while searching it folds the search
  /// results only.
  Widget _levelButtons(bool flat) {
    ref.watch(budgetCategoryQueryProvider);
    final enabled = !flat;
    void apply(int? level) {
      final cats = ref.read(budgetViewProvider).value?.categories ?? const [];
      _foldedSet().state =
          collapsedForLevel([
            for (final c in cats) CategoryInfo(c.id, c.name, c.parentId),
          ], level);
    }

    final entries = <(String, String, IconData?, int?)>[
      ('all', 'Open every level', Icons.unfold_more, null),
      ('1', 'Parents only', Icons.unfold_less, 1),
      ('2', 'Show 2 levels', null, 2),
      ('3', 'Show 3 levels', null, 3),
      ('4', 'Show 4 levels', null, 4),
    ];
    if (usePhoneLayout(context)) {
      return PopupMenuButton<int>(
        key: const ValueKey('cat-levels-menu'),
        tooltip: 'Open or fold levels',
        enabled: enabled,
        icon: const Icon(Icons.account_tree_outlined, size: 20),
        onSelected: (v) => apply(v == 0 ? null : v),
        itemBuilder: (_) => [
          for (final e in entries)
            PopupMenuItem(value: e.$4 ?? 0, child: Text(e.$2)),
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final e in entries)
          Tooltip(
            message: e.$2,
            child: InkWell(
              key: ValueKey('cat-level-${e.$1}'),
              borderRadius: BorderRadius.circular(8),
              onTap: enabled ? () => apply(e.$4) : null,
              child: SizedBox(
                width: 32,
                height: 32,
                child: Center(
                  child: e.$3 != null
                      ? Icon(e.$3, size: 20)
                      : Text(
                          e.$1,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: enabled
                                ? null
                                : Theme.of(context).disabledColor,
                          ),
                        ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _header(BuildContext context, bool showUrgency) {
    final s = Theme.of(context).textTheme.labelMedium;
    final base = ref.watch(
      budgetSettingsProvider.select((v) => v.value?.baseCurrency ?? 'EUR'),
    );
    Widget cell(double w, Widget child) =>
        SizedBox(width: w, child: Center(child: child));
    // Hover (Windows) or tap (touch) explains the currency of the sums.
    Widget money(Param p, String name) => Tooltip(
      message: '$name: all sums are counted in $base (the main currency from '
          'Budget settings), whatever currency an account is in',
      triggerMode: TooltipTriggerMode.tap,
      child: ParamIcon(p, size: 18, tooltip: false),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 2),
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text('Category', style: s),
            ),
          ),
          cell(_kPlanW, money(Param.plan, 'Plan')),
          cell(_kFactW, money(Param.actual, 'Fact')),
          if (showUrgency)
            cell(_kUrgencyW, const ParamIcon(Param.urgency, size: 18)),
          const SizedBox(width: 12),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = ref.watch(budgetCategoryRowsProvider)?.rows;
    final currency = ref.watch(
      budgetSettingsProvider.select((v) => v.value?.baseCurrency ?? 'EUR'),
    );
    final phone = usePhoneLayout(context);
    final query = ref.watch(budgetCategoryQueryProvider);
    final showUrgency = ref.watch(budgetShowUrgencyProvider);
    final toolbarHidden =
        phone &&
        ref.watch(
          devicePrefBoolProvider((kCategoriesToolbarHiddenPref, false)),
        );

    final Widget list;
    if (rows == null) {
      list = const Center(child: CircularProgressIndicator());
    } else if (rows.isEmpty) {
      list = Center(
        child: Text(query.isEmpty ? 'No categories yet.' : 'No matching categories.'),
      );
    } else {
      final indexById = {for (var i = 0; i < rows.length; i++) rows[i].id: i};
      list = ListView.builder(
        padding: phone
            ? const EdgeInsets.fromLTRB(12, 2, 12, 88)
            : const EdgeInsets.fromLTRB(4, 2, 4, 88),
        // A fixed height: layout cost is O(visible rows).
        itemExtent: phone ? _kPhoneRow : _kWideRow,
        itemCount: rows.length,
        findChildIndexCallback: (key) =>
            key is ValueKey<String> ? indexById[key.value] : null,
        itemBuilder: (context, i) =>
            _rowFor(rows[i], phone, showUrgency, currency),
      );
      // Rows that left the list are forgotten.
      if (_rowCache.length > rows.length * 2 + 16) {
        _rowCache.removeWhere((id, _) => !indexById.containsKey(id));
      }
    }

    // Phone: no outer glass panel, every row is its own card on the page; the
    // toolbar keeps its 12 px gutter by itself.
    Widget shell(Widget column) => phone
        ? Padding(padding: const EdgeInsets.only(top: 4), child: column)
        : Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            child: GlassSurface(
              radius: GlassTheme.radiusPanel,
              shadow: false,
              blurWindow: false,
              child: column,
            ),
          );
    return SavedViewsDefaultLoader(
      hooks: categoryViewHooks(ref),
      child: shell(
        Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
              child: Row(
                children: [
                  // A phone can hide the whole toolbar (search, sort, Flat,
                  // levels) to give the list the room.
                  if (!toolbarHidden)
                    Expanded(
                      child: AppSearchField(
                        key: const ValueKey('budget-categories-search'),
                        clearKey: const ValueKey('budget-categories-search-clear'),
                        controller: _search,
                        focusNode: _searchFocus,
                        onChanged: _onSearch,
                        decoration: const InputDecoration(
                          hintText: 'Search categories',
                          prefixIcon: Icon(Icons.search),
                          isDense: true,
                        ),
                      ),
                    )
                  else
                    const Spacer(),
                  if (phone)
                    IconButton(
                      key: const ValueKey('cat-toolbar-toggle'),
                      tooltip: toolbarHidden
                          ? 'Show search, sort and filters'
                          : 'Hide search, sort and filters',
                      icon: Badge(
                        isLabelVisible:
                            toolbarHidden &&
                            (query.isNotEmpty ||
                                ref.watch(budgetCategoryFlatProvider)),
                        smallSize: 8,
                        child: Icon(
                          toolbarHidden ? Icons.tune : Icons.expand_less,
                        ),
                      ),
                      onPressed: () => setDevicePrefBool(
                        ref,
                        kCategoriesToolbarHiddenPref,
                        !toolbarHidden,
                      ),
                    ),
                ],
              ),
            ),
            if (!toolbarHidden)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                child: _sortRow(),
              ),
            if (!toolbarHidden)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                child: SavedViewsBar(hooks: categoryViewHooks(ref)),
              ),
            if (!phone)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: _header(context, showUrgency),
              ),
            // A row's tint is an `Ink`, which paints on the nearest Material:
            // a local one, clipped to the list, keeps tinted rows from bleeding
            // over the header above or the screen edge below.
            if (_draggingId != null && _canDrop(_draggingId!, null))
              _TopLevelDropStrip(onDrop: (id) => _drop(id, null), canDrop: (id) => _canDrop(id, null)),
            Expanded(
              child: ClipRect(
                child: Material(type: MaterialType.transparency, child: list),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One category line: ~10 widgets, no tooltips, no per-row provider. The board
/// reuses the SAME widget instance while the row's view-model is unchanged, so
/// Flutter skips its rebuild (a widget's `==` cannot be overridden).
class _CategoryBoardRow extends StatelessWidget {
  const _CategoryBoardRow({
    super.key,
    required this.vm,
    required this.phone,
    required this.showUrgency,
    required this.currency,
    required this.onOpen,
    required this.onToggle,
    required this.canDrop,
    required this.onDrop,
    required this.onDragging,
  });

  /// Drag and drop: may [dragged] go under [target]; do it; a drag started
  /// (id) or ended (null).
  final bool Function(String dragged, String? target) canDrop;
  final void Function(String dragged, String? target) onDrop;
  final void Function(String? id) onDragging;

  final CategoryRowView vm;
  final bool phone;
  final bool showUrgency;

  /// The main currency code shown right of the phone's plan / fact figures.
  final String currency;
  final void Function(BudgetCategory) onOpen;
  final void Function(String) onToggle;

  @override
  Widget build(BuildContext context) {
    CategoryPerfCounters.rowBuilds++;
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final c = vm.category;
    // The urgency tint of the nearest upcoming action: the scale, white when
    // that action has no direction, none without an action.
    final tint = vm.unlinked
        ? emptyColors(dark: dark)
        : vm.urgency != null
        ? urgencyColors(vm.urgency!, dark: dark)
        : null;
    final fg = tint?.fg;
    final base = TextStyle(
      fontSize: 13.5,
      color: fg,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final small = TextStyle(
      fontSize: 11.5,
      color: (fg ?? scheme.onSurface).withValues(alpha: 0.65),
    );
    final over = vm.overPlan;
    // The bar: a standard progress bar with a 100 % marker; green within the
    // plan, red beyond the marker (income above plan is good: green). A tinted
    // row keeps to its own text colour (the part beyond the marker fainter).
    final geo = barGeometry(plan: vm.plan, fact: vm.fact, isIncome: c.isIncome);
    final inPlanColor = fg ?? Colors.green.shade600;
    final overColor = fg == null
        ? (geo.over ? scheme.error : Colors.green.shade600)
        : fg.withValues(alpha: 0.5);

    final leading = vm.hasChildren
        ? InkResponse(
            key: ValueKey('budget-cat-toggle-${vm.id}'),
            radius: 16,
            onTap: () => onToggle(vm.id),
            child: Icon(
              vm.collapsed ? Icons.chevron_right : Icons.expand_more,
              size: 20,
              color: fg,
            ),
          )
        : Icon(
            c.isIncome ? Icons.south_west : Icons.north_east,
            size: 14,
            color: fg ?? (c.isIncome ? Colors.green : scheme.error),
          );

    final name = Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  c.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: base.copyWith(
                    fontWeight: vm.hasChildren
                        ? FontWeight.w800
                        : (phone ? FontWeight.w600 : null),
                    fontSize: phone ? 15 : null,
                  ),
                ),
              ),
              if (vm.noRate)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Icon(Icons.warning_amber_rounded, size: 14, color: fg),
                ),
            ],
          ),
          if (phone) ...[
            // Two short rows: `amount per unit`, then `each N months · until
            // ... in <account>`.
            if (vm.amountLine != null ||
                vm.schedule != null ||
                vm.accountName != null)
              Text.rich(
                TextSpan(
                  children: [
                    if (vm.amountLine != null) TextSpan(text: vm.amountLine),
                    if (vm.schedule != null)
                      TextSpan(
                        text: vm.amountLine == null
                            ? vm.schedule
                            : ' · ${vm.schedule}',
                      ),
                    if (vm.accountName != null) ...[
                      TextSpan(
                        text: vm.amountLine == null && vm.schedule == null
                            ? 'in '
                            : ' · in ',
                      ),
                      WidgetSpan(
                        alignment: PlaceholderAlignment.middle,
                        child: AccountIcon(icon: vm.accountIcon, size: 12),
                      ),
                      TextSpan(text: ' ${vm.accountName}'),
                    ],
                  ],
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: small,
              ),
          ] else if (vm.subline != null || vm.accountName != null)
            Text.rich(
              TextSpan(
                children: [
                  if (vm.subline != null) TextSpan(text: vm.subline),
                  if (vm.accountName != null) ...[
                    TextSpan(text: vm.subline == null ? 'in ' : ' in '),
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: AccountIcon(icon: vm.accountIcon, size: 12),
                    ),
                    TextSpan(text: ' ${vm.accountName}'),
                  ],
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: small,
            ),
        ],
      ),
    );

    // A plan replaced by a parent's own plan: shown greyed, not counted.
    final notCountedIn = vm.planNotCountedIn;
    final planStyle = notCountedIn == null
        ? base
        : base.copyWith(color: scheme.onSurface.withValues(alpha: 0.4));
    Widget planText(Widget child) => notCountedIn == null
        ? child
        : Tooltip(
            key: ValueKey('cat-plan-not-counted-${vm.id}'),
            message: 'Not counted: planned in $notCountedIn',
            child: child,
          );

    Widget figures;
    if (phone) {
      // Each figure: its icon on the left, the number, then the currency code
      // (small) on the right.
      Widget line(Param param, String text, TextStyle style) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ParamIcon(param, size: 13, tooltip: false, color: fg),
          const SizedBox(width: 4),
          Text(text, style: style),
          const SizedBox(width: 3),
          Text(currency, style: small),
        ],
      );
      figures = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          planText(line(Param.plan, vm.planText, planStyle)),
          line(
            Param.actual,
            vm.factText,
            base.copyWith(
              fontWeight: FontWeight.w600,
              color: fg ?? (over ? scheme.error : null),
            ),
          ),
        ],
      );
    } else {
      figures = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: _kPlanW,
            child: planText(
              Text(vm.planText, textAlign: TextAlign.right, style: planStyle),
            ),
          ),
          SizedBox(
            width: _kFactW,
            child: Text(
              vm.factText,
              textAlign: TextAlign.right,
              style: base.copyWith(
                fontWeight: FontWeight.w600,
                color: fg ?? (over ? scheme.error : null),
              ),
            ),
          ),
        ],
      );
    }

    final urgency = !showUrgency
        ? const SizedBox.shrink()
        : vm.urgency == null
        ? SizedBox(width: phone ? 0 : _kUrgencyW)
        : SizedBox(
            width: phone ? 52 : _kUrgencyW,
            child: Text(
              vm.urgency!.toStringAsFixed(0),
              textAlign: TextAlign.center,
              style: base.copyWith(fontWeight: FontWeight.w700),
            ),
          );

    final content = Row(
      children: [
        SizedBox(width: 4.0 + vm.depth * 16),
        SizedBox(width: 24, child: Center(child: leading)),
        const SizedBox(width: 4),
        name,
        figures,
        urgency,
        const SizedBox(width: 12),
      ],
    );

    final row = InkWell(
      key: ValueKey('budget-category-${vm.id}'),
      borderRadius: BorderRadius.circular(12),
      onTap: () => onOpen(c),
      child: Stack(
        children: [
          // The text keeps clear of the bar below it.
          Positioned.fill(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: content,
            ),
          ),
          // "Used" (fact against plan): a bolder bar under the text, the full
          // row wide; the longest ratio of the list fills it and the others are
          // proportional (a tick marks 100 % once somebody is over plan).
          Positioned(
            left: 8,
            right: 8,
            bottom: 3,
            height: 5,
            child: CustomPaint(
              painter: _PlanBarPainter(
                geo.fill,
                geo.marker,
                geo.showMarker,
                inPlanColor,
                overColor,
                (fg ?? scheme.onSurface).withValues(alpha: 0.16),
                (fg ?? scheme.onSurface).withValues(alpha: 0.85),
              ),
            ),
          ),
        ],
      ),
    );

    return _CategoryDragTarget(
      vm: vm,
      phone: phone,
      canDrop: canDrop,
      onDrop: onDrop,
      onDragging: onDragging,
      child: _card(row, tint, phone),
    );
  }

  Widget _card(Widget row, ({Color bg, Color fg})? tint, bool phone) {
    if (phone) {
      // One distinct card per row; a group (has children) is a stronger fill.
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: GlassSurface(
          radius: 14,
          shadow: false,
          blurWindow: false,
          strength: vm.hasChildren ? 1.8 : 1,
          child: tint == null
              ? row
              : Ink(
                  decoration: BoxDecoration(
                    color: tint.bg,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: row,
                ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: tint == null
          ? row
          : Ink(
              decoration: BoxDecoration(
                color: tint.bg,
                borderRadius: BorderRadius.circular(12),
              ),
              child: row,
            ),
    );
  }
}

/// How much of the plan is used: a rounded track with a fill (capped at the
/// full width; spending above the plan is shown by the row's colour).
class _PlanBarPainter extends CustomPainter {
  _PlanBarPainter(
    this.fill,
    this.marker,
    this.showMarker,
    this.inPlan,
    this.over,
    this.track,
    this.tick,
  );

  /// Fractions of the track ([barGeometry]): the filled part, where 100 % is.
  final double fill;
  final double marker;
  final bool showMarker;
  final Color inPlan;
  final Color over;
  final Color track;
  final Color tick;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Radius.circular(size.height / 2);
    RRect segment(double from, double to) => RRect.fromRectAndRadius(
      Rect.fromLTWH(
        size.width * from.clamp(0.0, 1.0),
        0,
        size.width * (to.clamp(0.0, 1.0) - from.clamp(0.0, 1.0)),
        size.height,
      ),
      r,
    );
    canvas.drawRRect(segment(0, 1), Paint()..color = track);
    if (fill <= 0) return;
    if (showMarker) {
      // Up to 100 %: the plan colour; beyond the marker: over.
      canvas.drawRRect(segment(0, marker), Paint()..color = inPlan);
      if (fill > marker) {
        canvas.drawRect(
          Rect.fromLTWH(
            size.width * marker,
            0,
            size.width * (fill - marker),
            size.height,
          ),
          Paint()..color = over,
        );
      }
      // The 100 % marker.
      canvas.drawRect(
        Rect.fromLTWH(size.width * marker - 0.75, -2, 1.5, size.height + 4),
        Paint()..color = tick,
      );
    } else {
      canvas.drawRRect(segment(0, fill), Paint()..color = over);
    }
  }

  @override
  bool shouldRepaint(_PlanBarPainter old) =>
      old.fill != fill ||
      old.marker != marker ||
      old.showMarker != showMarker ||
      old.inPlan != inPlan ||
      old.over != over ||
      old.track != track ||
      old.tick != tick;
}

/// A board row as a drag source (desktop: drag; phone: long press, like the
/// Transactions list) and a drop target: dropping a category here puts it,
/// with its sub-categories, under this one. Lit while an allowed drop hovers.
class _CategoryDragTarget extends StatelessWidget {
  const _CategoryDragTarget({
    required this.vm,
    required this.phone,
    required this.canDrop,
    required this.onDrop,
    required this.onDragging,
    required this.child,
  });

  final CategoryRowView vm;
  final bool phone;
  final bool Function(String dragged, String? target) canDrop;
  final void Function(String dragged, String? target) onDrop;
  final void Function(String? id) onDragging;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = vm.category;
    final feedback = Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(10),
      color: scheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Text(c.name, style: const TextStyle(fontSize: 14)),
      ),
    );
    final ghost = Opacity(opacity: 0.4, child: child);
    final target = DragTarget<String>(
      onWillAcceptWithDetails: (d) => canDrop(d.data, vm.id),
      onAcceptWithDetails: (d) => onDrop(d.data, vm.id),
      builder: (context, candidates, _) => candidates.isEmpty
          ? child
          : DecoratedBox(
              key: ValueKey('cat-drop-target-${vm.id}'),
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                border: Border.all(color: scheme.primary, width: 2),
                borderRadius: BorderRadius.circular(12),
              ),
              child: child,
            ),
    );
    void started() => onDragging(vm.id);
    void ended(DraggableDetails _) => onDragging(null);
    return phone
        ? LongPressDraggable<String>(
            key: ValueKey('cat-drag-${vm.id}'),
            data: vm.id,
            feedback: feedback,
            childWhenDragging: ghost,
            onDragStarted: started,
            onDragEnd: ended,
            child: target,
          )
        : Draggable<String>(
            key: ValueKey('cat-drag-${vm.id}'),
            data: vm.id,
            feedback: feedback,
            childWhenDragging: ghost,
            onDragStarted: started,
            onDragEnd: ended,
            child: target,
          );
  }
}

/// Shown above the list while a sub-category is dragged: dropping it here
/// makes it a top-level category (its sub-categories go with it).
class _TopLevelDropStrip extends StatelessWidget {
  const _TopLevelDropStrip({required this.onDrop, required this.canDrop});

  final void Function(String id) onDrop;
  final bool Function(String id) canDrop;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<String>(
      onWillAcceptWithDetails: (d) => canDrop(d.data),
      onAcceptWithDetails: (d) => onDrop(d.data),
      builder: (context, candidates, _) => Container(
        key: const ValueKey('cat-drop-top-level'),
        margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        padding: const EdgeInsets.symmetric(vertical: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: candidates.isEmpty ? scheme.outline : scheme.primary,
            width: candidates.isEmpty ? 1 : 2,
          ),
          color: candidates.isEmpty ? null : scheme.primary.withValues(alpha: 0.08),
        ),
        child: const Text('Drop here to make it a top-level category'),
      ),
    );
  }
}
