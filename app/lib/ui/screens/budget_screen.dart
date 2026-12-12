import '../widgets/app_search_field.dart';
import '../search_targets.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../domain/budget_account_view.dart';
import '../../domain/budget_rules.dart';
import '../../domain/budget_tx_view_rules.dart';
import '../../domain/budget_service.dart';
import '../../domain/name_sort.dart';
import '../../domain/tx_drop_rules.dart';
import '../budget_providers.dart';
import '../undo.dart' show offerUndo, undoHistoryProvider;
import '../widgets/app_toast.dart' show rootOverlayOf;
import '../device_prefs.dart';
import '../saved_view_hooks.dart';
import '../saved_views_bar.dart'
    show SavedViewsBar, SavedViewsDefaultLoader;
import '../providers.dart'
    show actionUrgencyProvider, actionsWithDirectionsProvider, databaseProvider;
import '../theme/glass_theme.dart';
import '../urgency_colors.dart';
import '../widgets/action_tile.dart' show formatUrgency;
import '../layout.dart';
import '../time_format.dart' show formatClockTime, formatDateTime, wallFromUtc;
import '../open_entity.dart';
import '../widgets/account_icon.dart';
import '../widgets/budget_tx_options_panel.dart';
import '../widgets/tx_templates.dart';
import '../widgets/budget_categories_board.dart';
import '../widgets/budget_dialogs.dart';
import '../widgets/budget_format.dart';
import '../widgets/glass.dart';
import '../widgets/label_icon.dart';
import '../widgets/param_icons.dart';
import '../widgets/sort_chips.dart';

enum BudgetTab {
  overview('Overview'),
  categories('Categories'),
  transactions('Transactions'),
  accounts('Accounts');

  const BudgetTab(this.label);
  final String label;
}

/// The Budget section: money accounts, a category tree with plan-vs-fact
/// figures, and transactions that link to Actions.
class BudgetScreen extends ConsumerStatefulWidget {
  const BudgetScreen({super.key});

  @override
  ConsumerState<BudgetScreen> createState() => _BudgetScreenState();
}

class _BudgetScreenState extends ConsumerState<BudgetScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  final _visited = <BudgetTab>{BudgetTab.overview};

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: BudgetTab.values.length,
      vsync: this,
      animationDuration: Duration.zero,
    )..addListener(() => setState(() => _visited.add(_current)));
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  BudgetTab get _current => BudgetTab.values[_tabs.index];

  static Widget _viewFor(BudgetTab tab) => switch (tab) {
    BudgetTab.overview => const _OverviewView(),
    BudgetTab.categories => const _CategoriesView(),
    BudgetTab.transactions => const _TransactionsView(),
    BudgetTab.accounts => const _AccountsView(),
  };

  void _onFab() {
    switch (_current) {
      case BudgetTab.overview:
      case BudgetTab.transactions:
        BudgetTransactionDialog.show(context, quick: true);
      case BudgetTab.categories:
        BudgetCategoryDialog.show(context);
      case BudgetTab.accounts:
        BudgetAccountDialog.show(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(budgetSettingsProvider).value;
    final tab = _current;
    return Scaffold(
      body: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
                  child: GlassSurface(
                    radius: 20,
                    shadow: false,
                    blurWindow: false,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: TabBar(
                        key: const ValueKey('budget-switch'),
                        controller: _tabs,
                        // Four tabs do not fit a phone: scroll them.
                        isScrollable: usePhoneLayout(context),
                        tabAlignment: usePhoneLayout(context)
                            ? TabAlignment.start
                            : null,
                        splashFactory: NoSplash.splashFactory,
                        tabs: [
                          for (final t in BudgetTab.values)
                            Tab(
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  switch (t) {
                                    BudgetTab.overview => const Icon(
                                      Icons.pie_chart_outline,
                                      size: 18,
                                    ),
                                    BudgetTab.categories => const ParamIcon(
                                      Param.categories,
                                      size: 18,
                                      tooltip: false,
                                    ),
                                    BudgetTab.transactions => const ParamIcon(
                                      Param.transactions,
                                      size: 18,
                                      tooltip: false,
                                    ),
                                    BudgetTab.accounts => const ParamIcon(
                                      Param.accounts,
                                      size: 18,
                                      tooltip: false,
                                    ),
                                  },
                                  const SizedBox(width: 6),
                                  Text(t.label),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('budget-settings'),
                icon: const ParamIcon(Param.settings, size: 22, tooltip: false),
                tooltip: 'Budget settings',
                onPressed: settings == null
                    ? null
                    : () => BudgetSettingsDialog.show(context, settings),
              ),
              const SizedBox(width: 8),
            ],
          ),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                for (final t in BudgetTab.values)
                  if (_visited.contains(t) || t == tab)
                    Visibility(
                      key: ValueKey('budget-view-${t.name}'),
                      visible: t == tab,
                      maintainState: true,
                      child: ExcludeFocus(
                        excluding: t != tab,
                        child: _viewFor(t),
                      ),
                    ),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        heroTag: null,
        key: const ValueKey('budget-fab'),
        onPressed: _onFab,
        tooltip: switch (tab) {
          BudgetTab.overview || BudgetTab.transactions => 'Add transaction',
          BudgetTab.categories => 'New category',
          BudgetTab.accounts => 'New account',
        },
        child: const Icon(Icons.add),
      ),
    );
  }
}

// ---- shared bits ------------------------------------------------------------

/// The tint of a budget row/card from the urgency of its related action: WHITE
/// when that action has no growth direction ("fill me in"), the urgency scale
/// when it has one, null (plain glass) when there is no action at all.
({Color bg, Color fg})? _urgencyTint(
  BuildContext context, {
  double? urgency,
  bool unlinked = false,
}) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  if (unlinked) return emptyColors(dark: dark);
  if (urgency != null) return urgencyColors(urgency, dark: dark);
  return null;
}

Widget _card({required Widget child, EdgeInsets? padding}) => Padding(
  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
  child: GlassSurface(
    radius: 16,
    shadow: false,
    blurWindow: false,
    child: Padding(padding: padding ?? const EdgeInsets.all(12), child: child),
  ),
);

Widget _loading(AsyncValue<BudgetView> v, Widget Function(BudgetView) data) =>
    v.when(
      data: data,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Error: $e')),
    );

// ---- overview ---------------------------------------------------------------

class _OverviewView extends ConsumerStatefulWidget {
  const _OverviewView();

  @override
  ConsumerState<_OverviewView> createState() => _OverviewViewState();
}

class _OverviewViewState extends ConsumerState<_OverviewView> {
  bool _leavesOnly = false;

  Future<void> _setMonths(BudgetSettings s, int months) {
    if (months < 1) return Future.value();
    return ref
        .read(budgetServiceProvider)
        .saveSettings(
          BudgetSettings(
            baseCurrency: s.baseCurrency,
            periodMonths: months,
            tolerance: s.tolerance,
            showUrgency: s.showUrgency,
          ),
        );
  }

  Future<void> _pickAsOf(BudgetView view) async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: budgetLocalDay(view.period.asOf),
      firstDate: DateTime(now.year - 10),
      lastDate: DateTime(now.year + 10),
    );
    if (picked != null) {
      ref.read(budgetAsOfProvider.notifier).state = budgetNoonUtc(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final asOf = ref.watch(budgetAsOfProvider);
    final hiddenIds =
        ref.watch(budgetOverviewHiddenProvider).value ?? const <String>{};
    void toggleHidden(String id) =>
        toggleOverviewHidden(ref.read(databaseProvider), id);
    return _loading(ref.watch(budgetViewProvider), (view) {
      final s = view.settings;
      final snap = view.snapshot;
      final cur = s.baseCurrency;
      final period = view.period;
      final byId = view.categoryById;
      final hasChild = {
        for (final c in view.categories)
          if (c.parentId != null && byId.containsKey(c.parentId)) c.parentId!,
      };

      final shortfall = <_BoardEntry>[],
          surplus = <_BoardEntry>[],
          within = <_BoardEntry>[],
          hidden = <_BoardEntry>[];
      // Categories that ended before the as-of day stay out of the boards (the
      // totals above still count them); "Leaves only" folds same-name price
      // variants into their parent.
      final cats = [for (final c in view.categories) budgetCatFromRow(c)];
      final ended = endedCategoryIds(cats, period.asOf);
      final collapse = collapseSameNameLeaves(cats);
      for (final c in view.categories) {
        final isTop = c.parentId == null || !byId.containsKey(c.parentId);
        final include = _leavesOnly
            ? collapse.show.contains(c.id) ||
                  (!hasChild.contains(c.id) && !collapse.hide.contains(c.id))
            : isTop;
        if (ended.contains(c.id)) continue;
        final f = snap.byCategory[c.id];
        if (!include || f == null || (f.factBase == 0 && f.planBase == 0)) {
          continue;
        }
        final entry = _BoardEntry(
          c,
          f,
          planNotCountedIn: byId[f.planOverriddenBy]?.name,
        );
        if (hiddenIds.contains(c.id)) {
          hidden.add(entry);
          continue;
        }
        switch (classifyPlanFact(f.factBase, f.planBase, s.tolerance)) {
          case BoardColumn.shortfall:
            shortfall.add(entry);
          case BoardColumn.surplus:
            surplus.add(entry);
          case BoardColumn.within:
            within.add(entry);
        }
      }
      int byName(_BoardEntry a, _BoardEntry b) =>
          compareIgnoringEmoji(a.category.name, b.category.name);
      shortfall.sort(byName);
      surplus.sort(byName);
      within.sort(byName);
      hidden.sort(byName);
      // The total gap (fact - plan, signed) of everything in a board.
      double gap(List<_BoardEntry> list) => round2(
        list.fold(0.0, (t, e) => t + e.figures.factBase - e.figures.planBase),
      );
      final shortfallGap = gap(shortfall), surplusGap = gap(surplus);

      final boards = [
        _BoardColumn(
          columnKey: 'shortfall',
          semanticTitle: 'Shortfall ${budgetMoney(shortfallGap)} $cur',
          title: const ['Shortfall'],
          total: '${budgetMoney(shortfallGap)} $cur',
          entries: shortfall,
          onToggleHidden: toggleHidden,
        ),
        _BoardColumn(
          columnKey: 'surplus',
          semanticTitle: 'Surplus ${budgetMoney(surplusGap)} $cur',
          title: const ['Surplus'],
          total: '${budgetMoney(surplusGap)} $cur',
          entries: surplus,
          onToggleHidden: toggleHidden,
        ),
        _BoardColumn(
          columnKey: 'within',
          semanticTitle: 'Close to plan (±${budgetNumber(s.tolerance)})',
          title: ['Close to ', Param.plan, ' (±${budgetNumber(s.tolerance)})'],
          entries: within,
          onToggleHidden: toggleHidden,
        ),
      ];
      // The categories hidden with the eye icon: one group under the boards,
      // where the same eye icon brings each one back.
      final hiddenBoard = hidden.isEmpty
          ? null
          : _BoardColumn(
              columnKey: 'hidden',
              semanticTitle: 'Hidden',
              title: const ['Hidden'],
              entries: hidden,
              onToggleHidden: toggleHidden,
              hiddenGroup: true,
            );
      if (usePhoneLayout(context)) {
        return _phoneOverview(
          context,
          view: view,
          asOf: asOf,
          boards: [...boards, ?hiddenBoard],
        );
      }
      return ListView(
        padding: const EdgeInsets.only(bottom: 88),
        children: [
          _card(
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Period'),
                IconButton(
                  key: const ValueKey('budget-months-minus'),
                  icon: const Icon(Icons.remove),
                  tooltip: 'Shorter period',
                  onPressed: () => _setMonths(s, s.periodMonths - 1),
                ),
                Text('${s.periodMonths} months'),
                IconButton(
                  key: const ValueKey('budget-months-plus'),
                  icon: const Icon(Icons.add),
                  tooltip: 'Longer period',
                  onPressed: () => _setMonths(s, s.periodMonths + 1),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  key: const ValueKey('budget-as-of'),
                  icon: const Icon(Icons.event),
                  label: Text(
                    asOf == null ? 'As of today' : 'As of ${budgetDate(asOf)}',
                  ),
                  onPressed: () => _pickAsOf(view),
                ),
                if (asOf != null)
                  IconButton(
                    key: const ValueKey('budget-as-of-reset'),
                    icon: const Icon(Icons.today),
                    tooltip: 'Back to today',
                    onPressed: () =>
                        ref.read(budgetAsOfProvider.notifier).state = null,
                  ),
              ],
            ),
          ),
          _card(
            child: Wrap(
              spacing: 32,
              runSpacing: 12,
              children: [
                _Figure(
                  key: const ValueKey('budget-plan-total'),
                  icon: Param.plan,
                  label:
                      '${budgetDate(period.asOf)} – ${budgetDate(period.planEnd)}',
                  value: snap.planTotal,
                  currency: cur,
                ),
                _Figure(
                  key: const ValueKey('budget-fact-total'),
                  icon: Param.actual,
                  label:
                      '${budgetDate(period.factStart)} – ${budgetDate(period.asOf)}',
                  value: snap.factTotal,
                  currency: cur,
                ),
                _Figure(
                  key: const ValueKey('budget-position'),
                  label: 'Position',
                  trailingIcons: const [Param.plan, Param.actual],
                  value: snap.position,
                  currency: cur,
                  strong: true,
                ),
                if (snap.noRate)
                  const Tooltip(
                    message:
                        'Some categories have no account or rate, so they are '
                        'left out of these totals.',
                    child: Chip(
                      avatar: Icon(Icons.warning_amber_rounded, size: 18),
                      label: Text('Some amounts have no rate'),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Categories vs plan',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                const Text('Leaves only'),
                Switch(
                  key: const ValueKey('budget-leaves-only'),
                  value: _leavesOnly,
                  onChanged: (v) => setState(() => _leavesOnly = v),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: usePhoneLayout(context)
                // A phone stacks the three boards: side by side they are
                // ~110 px wide each.
                ? Column(children: boards)
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [for (final b in boards) Expanded(child: b)],
                  ),
          ),
          if (hiddenBoard != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: hiddenBoard,
            ),
        ],
      );
    });
  }

  /// Phone: flat sections. One row of period controls, one summary card with
  /// Plan / Fact / Position as labelled columns, then the boards as section
  /// headers with flat rows (a coloured edge, no nested glass).
  Widget _phoneOverview(
    BuildContext context, {
    required BudgetView view,
    required DateTime? asOf,
    required List<_BoardColumn> boards,
  }) {
    final s = view.settings;
    final snap = view.snapshot;
    final period = view.period;
    final cur = s.baseCurrency;
    final g = context.glass;
    return ListView(
      padding: const EdgeInsets.only(bottom: 88),
      children: [
        _card(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Row(
            children: [
              IconButton(
                key: const ValueKey('budget-months-minus'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.remove),
                tooltip: 'Shorter period',
                onPressed: () => _setMonths(s, s.periodMonths - 1),
              ),
              Text(
                '${s.periodMonths} months',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              IconButton(
                key: const ValueKey('budget-months-plus'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.add),
                tooltip: 'Longer period',
                onPressed: () => _setMonths(s, s.periodMonths + 1),
              ),
              const Spacer(),
              // Below ~320 px the label does not fit next to the period
              // controls: the button keeps its key and says it in a tooltip.
              if (MediaQuery.sizeOf(context).width < 320)
                IconButton(
                  key: const ValueKey('budget-as-of'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.event, size: 18),
                  tooltip: asOf == null
                      ? 'As of today'
                      : 'As of ${budgetDate(asOf)}',
                  onPressed: () => _pickAsOf(view),
                )
              else
                Flexible(
                  child: TextButton.icon(
                    key: const ValueKey('budget-as-of'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.event, size: 18),
                    label: Text(
                      asOf == null ? 'As of today' : 'As of ${budgetDate(asOf)}',
                      overflow: TextOverflow.ellipsis,
                    ),
                    onPressed: () => _pickAsOf(view),
                  ),
                ),
              if (asOf != null)
                IconButton(
                  key: const ValueKey('budget-as-of-reset'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.today),
                  tooltip: 'Back to today',
                  onPressed: () =>
                      ref.read(budgetAsOfProvider.notifier).state = null,
                ),
            ],
          ),
        ),
        _card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _PhoneFigure(
                      key: const ValueKey('budget-plan-total'),
                      icon: Param.plan,
                      label: 'Plan',
                      range:
                          '${budgetDate(period.asOf)} – ${budgetDate(period.planEnd)}',
                      value: snap.planTotal,
                      currency: cur,
                    ),
                  ),
                  Expanded(
                    child: _PhoneFigure(
                      key: const ValueKey('budget-fact-total'),
                      icon: Param.actual,
                      label: 'Fact',
                      range:
                          '${budgetDate(period.factStart)} – ${budgetDate(period.asOf)}',
                      value: snap.factTotal,
                      currency: cur,
                    ),
                  ),
                  Expanded(
                    child: _PhoneFigure(
                      key: const ValueKey('budget-position'),
                      label: 'Position',
                      range: 'Plan + Fact',
                      value: snap.position,
                      currency: cur,
                      strong: true,
                    ),
                  ),
                ],
              ),
              if (snap.noRate)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Tooltip(
                    message:
                        'Some categories have no account or rate, so they are '
                        'left out of these totals.',
                    child: Chip(
                      avatar: Icon(Icons.warning_amber_rounded, size: 18),
                      label: Text('Some amounts have no rate'),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Categories vs plan',
                  style: Theme.of(
                    context,
                  ).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              Text(
                'Leaves only',
                style: TextStyle(fontSize: 13, color: g.textSecondary),
              ),
              Switch(
                key: const ValueKey('budget-leaves-only'),
                value: _leavesOnly,
                onChanged: (v) => setState(() => _leavesOnly = v),
              ),
            ],
          ),
        ),
        ...boards,
      ],
    );
  }
}

class _BoardEntry {
  const _BoardEntry(this.category, this.figures, {this.planNotCountedIn});
  final BudgetCategory category;
  final CategoryFigures figures;

  /// The parent whose own plan replaces this one (plan shown greyed).
  final String? planNotCountedIn;
}

class _Figure extends StatelessWidget {
  const _Figure({
    super.key,
    required this.label,
    required this.value,
    required this.currency,
    this.icon,
    this.trailingIcons = const [],
    this.strong = false,
  });

  /// The words (a date range, "Position"); a Plan/Fact [icon] replaces the
  /// word that used to lead it, [trailingIcons] sit after it.
  final String label;
  final Param? icon;
  final List<Param> trailingIcons;
  final double value;
  final String currency;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              ParamIcon(icon!, size: 18, tapToShow: true),
              const SizedBox(width: 4),
            ],
            Text(label, style: theme.textTheme.bodySmall),
            for (final p in trailingIcons) ...[
              const SizedBox(width: 4),
              ParamIcon(p, size: 16, tapToShow: true),
            ],
          ],
        ),
        const SizedBox(height: 2),
        Text(
          '${budgetMoney(value, sign: true)} $currency',
          style: TextStyle(
            fontSize: strong ? 22 : 18,
            fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
            color: value < 0 ? theme.colorScheme.error : null,
          ),
        ),
      ],
    );
  }
}

/// One of the three summary columns of the phone Overview: a label, the date
/// range small under it, then the amount (scaled down rather than wrapped).
class _PhoneFigure extends StatelessWidget {
  const _PhoneFigure({
    super.key,
    required this.label,
    required this.range,
    required this.value,
    required this.currency,
    this.icon,
    this.strong = false,
  });

  final String label;
  final String range;
  final Param? icon;
  final double value;
  final String currency;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final g = context.glass;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              ParamIcon(icon!, size: 16, tapToShow: true),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          range,
          maxLines: 2,
          style: TextStyle(fontSize: 11, color: g.textSecondary, height: 1.2),
        ),
        const SizedBox(height: 6),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Text(
            '${budgetMoney(value, sign: true)} $currency',
            style: TextStyle(
              fontSize: 16,
              fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: value < 0 ? theme.colorScheme.error : null,
            ),
          ),
          ),
        ),
      ],
    );
  }
}

class _BoardColumn extends ConsumerWidget {
  const _BoardColumn({
    required this.columnKey,
    required this.title,
    required this.semanticTitle,
    required this.entries,
    required this.onToggleHidden,
    this.hiddenGroup = false,
    this.total,
  });

  final String columnKey;

  /// The board's total gap (fact - plan) as text, after the title.
  final String? total;

  /// Hides a category from the boards, or (in the [hiddenGroup]) shows it.
  final void Function(String categoryId) onToggleHidden;

  /// The "Hidden" group under the boards: its eye icons bring a category back.
  final bool hiddenGroup;

  /// The title as text pieces and [Param] icons, e.g. `[plan, ' above ',
  /// actual]`: the words Plan/Fact are icons everywhere.
  final List<Object> title;

  /// The same title as plain words (accessibility, tests).
  final String semanticTitle;
  final List<_BoardEntry> entries;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (usePhoneLayout(context)) return _phoneSection(context);
    return Padding(
      padding: const EdgeInsets.all(4),
      child: GlassSurface(
        key: ValueKey('budget-board-$columnKey'),
        radius: 16,
        shadow: false,
        blurWindow: false,
        child: DecoratedBox(
          // Green = Surplus (better than plan), red = Shortfall (worse).
          decoration: BoxDecoration(
            color: switch (columnKey) {
              'surplus' => _boardGreen(context),
              'shortfall' => _boardRed(context),
              _ => null,
            },
            borderRadius: BorderRadius.circular(16),
          ),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  label: semanticTitle,
                  child: ExcludeSemantics(
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final part in title)
                          part is Param
                              ? Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  child: ParamIcon(
                                    part,
                                    size: 18,
                                    tooltip: false,
                                    color: DefaultTextStyle.of(context)
                                        .style
                                        .color,
                                  ),
                                )
                              : Text(
                                  part as String,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                        if (total case final t?) _totalText(t),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                if (entries.isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: Text('—', textAlign: TextAlign.center),
                  ),
                for (final e in entries)
                  _BoardEntryBlock(
                    entry: e,
                    hidden: hiddenGroup,
                    onToggleHidden: () => onToggleHidden(e.category.id),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _totalText(String text) => Padding(
    padding: const EdgeInsets.only(left: 8),
    child: Text(
      text,
      key: ValueKey('budget-board-total-$columnKey'),
      style: const TextStyle(
        fontWeight: FontWeight.w600,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    ),
  );

  /// Phone: a section header (title + count) and flat rows, each with a 3 px
  /// edge in the board's colour.
  Widget _phoneSection(BuildContext context) {
    final g = context.glass;
    final edge = switch (columnKey) {
      'surplus' => const Color(0xFF2E9E5B),
      'shortfall' => const Color(0xFFD9534F),
      _ => g.textSecondary.withValues(alpha: 0.5),
    };
    final fill = switch (columnKey) {
      'surplus' => _boardGreen(context),
      'shortfall' => _boardRed(context),
      _ => null,
    };
    return Column(
      key: ValueKey('budget-board-$columnKey'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  label: semanticTitle,
                  child: ExcludeSemantics(
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final part in title)
                          part is Param
                              ? Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  child: ParamIcon(
                                    part,
                                    size: 18,
                                    tooltip: false,
                                    color: DefaultTextStyle.of(
                                      context,
                                    ).style.color,
                                  ),
                                )
                              : Text(
                                  part as String,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                        if (total case final t?) _totalText(t),
                      ],
                    ),
                  ),
                ),
              ),
              Text(
                '${entries.length}',
                style: TextStyle(fontSize: 13, color: g.textSecondary),
              ),
            ],
          ),
        ),
        if (entries.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text('—', style: TextStyle(color: g.textSecondary)),
          ),
        for (final e in entries)
          _PhoneBoardRow(
            entry: e,
            edge: edge,
            fill: fill,
            hidden: hiddenGroup,
            onToggleHidden: () => onToggleHidden(e.category.id),
          ),
      ],
    );
  }
}

/// One category of a phone board: a flat tinted row with a coloured left edge,
/// the name and the plan / fact figures sharing the line when they fit.
class _PhoneBoardRow extends StatelessWidget {
  const _PhoneBoardRow({
    required this.entry,
    required this.edge,
    required this.fill,
    required this.hidden,
    required this.onToggleHidden,
  });

  final _BoardEntry entry;
  final Color edge;
  final Color? fill;
  final bool hidden;
  final VoidCallback onToggleHidden;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final g = context.glass;
    final small = TextStyle(
      fontSize: 13,
      fontFeatures: const [FontFeature.tabularFigures()],
      color: g.textPrimary,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: fill ?? g.fill.withValues(alpha: g.fill.a * 0.6),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Stack(
          children: [
            Positioned(
              left: 0,
              top: 8,
              bottom: 8,
              width: 3,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: edge,
                  borderRadius: const BorderRadius.horizontal(
                    right: Radius.circular(2),
                  ),
                ),
              ),
            ),
            Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: ValueKey('budget-board-${e.category.id}'),
                borderRadius: BorderRadius.circular(12),
                onTap: () =>
                    BudgetCategoryDialog.show(context, existing: e.category),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 9, 12, 9),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 10,
                          runSpacing: 2,
                          children: [
                            Text(
                              e.category.name,
                              style: Theme.of(context).textTheme.titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            _boardFigures(e, small),
                          ],
                        ),
                      ),
                      _HideToggle(
                        categoryId: e.category.id,
                        hidden: hidden,
                        onPressed: onToggleHidden,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One category of a board as its own rounded glass block: the name, then the
/// plan and the fact (icons, not words) with their amounts.
class _BoardEntryBlock extends StatelessWidget {
  const _BoardEntryBlock({
    required this.entry,
    required this.hidden,
    required this.onToggleHidden,
  });

  final _BoardEntry entry;
  final bool hidden;
  final VoidCallback onToggleHidden;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final small = Theme.of(context).textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: GlassSurface(
        radius: 14,
        shadow: false,
        blurWindow: false,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey('budget-board-${e.category.id}'),
            borderRadius: BorderRadius.circular(14),
            onTap: () =>
                BudgetCategoryDialog.show(context, existing: e.category),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: Text(e.category.name)),
                      _HideToggle(
                        categoryId: e.category.id,
                        hidden: hidden,
                        onPressed: onToggleHidden,
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  _boardFigures(e, small),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// `plan [plan] |fact - plan| [fact] fact` of a board entry; scaled down
/// rather than wrapped when the column is narrow.
Widget _boardFigures(_BoardEntry e, TextStyle? style) => FittedBox(
  fit: BoxFit.scaleDown,
  alignment: Alignment.centerLeft,
  child: PlanFactLine(
    plan: budgetMoney(e.figures.planBase),
    diff: budgetMoney((e.figures.factBase - e.figures.planBase).abs()),
    fact: budgetMoney(e.figures.factBase),
    style: style,
    diffKey: ValueKey('budget-board-diff-${e.category.id}'),
    planNotCountedIn: e.planNotCountedIn,
  ),
);

/// The eye icon in a board entry's top-right corner: hides the category into
/// the "Hidden" group, or (there) brings it back.
class _HideToggle extends StatelessWidget {
  const _HideToggle({
    required this.categoryId,
    required this.hidden,
    required this.onPressed,
  });

  final String categoryId;
  final bool hidden;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    key: ValueKey('budget-hide-$categoryId'),
    tooltip: hidden ? 'Show on the boards' : 'Hide (move to Hidden)',
    visualDensity: VisualDensity.compact,
    padding: EdgeInsets.zero,
    constraints: const BoxConstraints.tightFor(width: 28, height: 24),
    iconSize: 18,
    color: context.glass.textSecondary,
    icon: Icon(
      hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined,
    ),
    onPressed: onPressed,
  );
}

/// Soft tints for the plan-vs-actual boards (translucent over the glass, so
/// the normal text colour keeps its contrast in light and dark).
Color _boardGreen(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0x4D2E9E5B)
    : const Color(0x6694E2B1);

Color _boardRed(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0x4DD9534F)
    : const Color(0x66F4A3A0);

// ---- categories -------------------------------------------------------------

/// The Categories tab: one glass board (search, sort levels, Flat switch, fixed
/// height rows) in `widgets/budget_categories_board.dart`.
class _CategoriesView extends ConsumerWidget {
  const _CategoriesView();

  @override
  Widget build(BuildContext context, WidgetRef ref) => BudgetCategoriesBoard(
    onOpen: (c) => BudgetCategoryDialog.show(context, existing: c),
  );
}

// ---- transactions -----------------------------------------------------------

class _TransactionsView extends ConsumerStatefulWidget {
  const _TransactionsView();

  @override
  ConsumerState<_TransactionsView> createState() => _TransactionsViewState();
}

class _TransactionsViewState extends ConsumerState<_TransactionsView>
    with SearchTargetState<_TransactionsView> {
  String _query = '';
  final _searchText = TextEditingController();
  final _searchFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    registerSearchTarget();
  }

  // Ctrl+F: focus the search field and select its text.
  @override
  void openSearch() => focusSearchField(_searchFocus, _searchText);

  @override
  void dispose() {
    unregisterSearchTarget();
    _searchText.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  /// Whether dropping [item] on [drop] would change it (else the group does
  /// not light up and the drop is refused).
  bool _dropChanges(TxDrop drop, BudgetTxItem? item) =>
      item != null &&
      txDropChanges(
        drop,
        actionId: item.row.actionId,
        categoryId: item.row.categoryId,
        date: item.date,
      );

  /// A transaction was dropped on a group: change it, offer Undo.
  /// [groupName] names the target in the toast (null = a row was the target).
  Future<void> _dropTx(String txId, TxDrop drop, String? groupName) async {
    final overlay = rootOverlayOf(context);
    final service = ref.read(budgetServiceProvider);
    final history = ref.read(undoHistoryProvider.notifier);
    final before = await service.dropTransaction(txId, drop);
    if (before == null) return;
    final what = before.name.isEmpty ? 'the transaction' : '"${before.name}"';
    offerUndo(
      overlay,
      history,
      groupName == null ? 'Moved $what' : 'Moved $what to $groupName',
      () => service.restoreTransaction(before),
    );
  }

  bool _showOptions = false;
  bool _showTemplates = false;

  static double _amount(BudgetTransaction t) =>
      (t.isIncome ? 1 : -1) *
      (t.isAmount ? t.quantity : t.unitPrice * t.quantity);

  @override
  Widget build(BuildContext context) {
    final sort = ref.watch(budgetTxSortProvider);
    final flags = ref.watch(budgetTxSearchFlagsProvider);
    final filters = ref.watch(budgetTxFiltersProvider);
    final grouping = ref.watch(budgetTxGroupProvider);
    final collapsed = ref.watch(budgetTxCollapsedProvider);
    final phone = usePhoneLayout(context);
    // Device-local: which values and whether the totals show.
    // A wide window has room for all three values: always shown there (the
    // choice is a phone's).
    final prefCols = _TxCols(
      ref.watch(devicePrefBoolProvider((kTxCountingPref, true))),
      ref.watch(devicePrefBoolProvider((kTxInteractPref, true))),
      ref.watch(devicePrefBoolProvider((kTxMainPref, true))),
      balance: ref.watch(devicePrefBoolProvider((kTxBalancePref, true))),
    );
    // Wide: every value column; the rates and the balance too when there is
    // room for them.
    final width = MediaQuery.sizeOf(context).width;
    final cols = phone
        ? prefCols
        : _TxCols(
            true,
            true,
            true,
            rates: width >= _kTxRatesMinWidth,
            balance: width >= _kTxBalanceMinWidth,
          );
    final showTotals = ref.watch(devicePrefBoolProvider((kTxTotalsPref, true)));
    final optionsActive =
        filters.active ||
        flags != const TxSearchFlags() ||
        !listEquals(sort, kDefaultTxSort);
    return SavedViewsDefaultLoader(
      hooks: txViewHooks(ref),
      child: _loading(ref.watch(budgetViewProvider), (view) {
      final cats = view.categoryById;
      final accounts = view.accountById;
      final now = DateTime.now().toUtc();

      final byId = {for (final t in view.transactions) t.row.id: t};
      final rowViews = [
        for (final t in view.transactions)
          TxRowView(
            id: t.row.id,
            name: t.row.name,
            categoryId: t.row.categoryId,
            categoryName: cats[t.row.categoryId]?.name ?? '',
            // The account the money moves through (Interactional), the one
            // the balances use; the Accounts filter and grouping follow it.
            accountId: t.row.accountUseId,
            actionName: t.actionName ?? '',
            linked: t.row.actionId != null,
            actionId: t.row.actionId,
            date: t.date,
            amount: _amount(t.row),
          ),
      ];
      final rowById = {for (final r in rowViews) r.id: r};
      final ids = arrangeTransactionIds(
        rows: rowViews,
        sort: sort,
        filters: filters,
        query: _query,
        flags: flags,
        descendants: categoryWithDescendants({
          for (final c in view.categories) c.id: c.parentId,
        }),
      );
      final items = [for (final id in ids) byId[id]!];
      // Day headings only make sense while the list is in date order.
      final byDate = sort.isNotEmpty && sort.first.field == TxSortField.date;

      // Each transaction in the three currencies, and the totals of the whole
      // filtered list and of every group.
      final base = view.settings.baseCurrency;
      final acctRules = {
        for (final a in view.accounts) a.id: budgetAcctFromRow(a),
      };
      final amounts = {
        for (final t in items) t.row.id: transactionAmounts(t.toRules(), acctRules),
      };
      // Each transaction's account balance right after it, over ALL
      // transactions (filters do not change a balance).
      final balanceAfter = runningBalances(
        accounts: acctRules.values.toList(),
        transactions: [for (final t in view.transactions) t.toRules()],
      );
      void addTo(TxTotals totals, BudgetTxItem t) {
        totals.add(
          amounts[t.row.id]!,
          countCurrency: accounts[t.row.accountCountId]?.currency ?? '',
          interactCurrency: accounts[t.row.accountUseId]?.currency,
        );
        final bal = balanceAfter[t.row.id];
        final use = t.row.accountUseId;
        if (bal != null && use != null) {
          totals.noteBalance(
            use,
            order:
                '${t.date.microsecondsSinceEpoch.toString().padLeft(20, '0')}|${t.row.id}',
            balance: bal,
            currency: accounts[use]?.currency ?? '',
          );
        }
      }
      final overall = TxTotals();
      for (final t in items) {
        addTo(overall, t);
      }
      // Plan and fact of the budget period for the categories the filters leave.
      final figureIds = figureCategoryIds(
        txCategoryIds: [for (final t in items) ?t.row.categoryId],
        filters: filters,
        parentOf: {for (final c in view.categories) c.id: c.parentId},
      );
      var planSum = 0.0;
      var factSum = 0.0;
      for (final id in figureIds) {
        final f = view.snapshot.byCategory[id];
        if (f == null) continue;
        planSum += f.planBase;
        factSum += f.factBase;
      }
      final figures = _TxFigures(planSum, factSum);
      final groups = groupTransactionRows(
        [for (final id in ids) rowById[id]!],
        grouping,
        accountName: (id) => accounts[id]?.name ?? 'Account',
        dayKey: budgetDate,
      );
      final grouped = grouping != TxGroupBy.none;
      final nestedMode = grouping == TxGroupBy.dateAction;
      // Rows sit a little to the right, under the deepest header: their card
      // edge lines up with that header's chevron (see `_GroupHeader` padding).
      final tileIndent = nestedMode
          ? (phone ? 20.0 : 32.0)
          : grouped
          ? (phone ? 4.0 : 16.0)
          : 0.0;
      // The flat list: group headers (folded groups hide their rows), day
      // headings and tiles.
      final entries = <Object>[];
      // Drag and drop: the target each transaction row stands for (its
      // innermost group), by transaction id.
      final dropOfTx = <String, TxDrop>{};
      TxTotals totalsOf(TxGroup g) {
        final totals = TxTotals();
        for (final id in g.ids) {
          addTo(totals, byId[id]!);
        }
        return totals;
      }
      if (nestedMode) {
        for (final day in groups) {
          final first = byId[day.ids.first]!.date;
          final dayFolded = collapsed.contains(day.key);
          entries.add(
            _GroupEntry(
              day,
              totalsOf(day),
              dayFolded,
              title: budgetDate(first) + (first.isAfter(now) ? '  · planned' : ''),
              isDay: true,
              drop: TxDrop.day(first),
            ),
          );
          if (dayFolded) continue;
          for (final a in day.children) {
            final aFolded = collapsed.contains(a.key);
            final firstTx = byId[a.ids.first]!;
            final actionId = firstTx.row.actionId;
            // Only the time: the date is in the day header (none for an
            // all-day action, which starts at midnight).
            String? when;
            if (actionId != null) {
              final wall = wallFromUtc(firstTx.date);
              if (wall.hour != 0 || wall.minute != 0) {
                when = formatClockTime(firstTx.date);
              }
            }
            // An action group links to it; "No action" unlinks onto this day.
            final aDrop = actionId != null
                ? TxDrop.action(actionId)
                : TxDrop.unlink(day: first);
            entries.add(
              _GroupEntry(
                a,
                totalsOf(a),
                aFolded,
                subtitle: when,
                nested: true,
                actionId: actionId,
                drop: aDrop,
              ),
            );
            for (final id in a.ids) {
              dropOfTx[id] = aDrop;
            }
            if (aFolded) continue;
            for (final id in a.ids) {
              entries.add(byId[id]!);
            }
          }
        }
      }
      for (final g in nestedMode ? const <TxGroup>[] : groups) {
        final totals = TxTotals();
        for (final id in g.ids) {
          addTo(totals, byId[id]!);
        }
        final folded = grouped && collapsed.contains(g.key);
        // An action group shows the action's date and time (its transactions
        // follow it, so the first one has it).
        String? when;
        if (grouping == TxGroupBy.action &&
            g.key.isNotEmpty &&
            g.ids.isNotEmpty) {
          final d = byId[g.ids.first]!.date;
          final wall = wallFromUtc(d);
          when = formatDateTime(
            wall,
            includeTime: wall.hour != 0 || wall.minute != 0,
          );
        }
        // Action and category groups take drops (account groups do not: a
        // transaction's accounts come from its category).
        final gDrop = switch (grouping) {
          TxGroupBy.action =>
            g.key.isEmpty ? const TxDrop.unlink() : TxDrop.action(g.key),
          TxGroupBy.category => g.key.isEmpty ? null : TxDrop.category(g.key),
          _ => null,
        };
        if (gDrop != null) {
          for (final id in g.ids) {
            dropOfTx[id] = gDrop;
          }
        }
        if (grouped) {
          entries.add(
            _GroupEntry(g, totals, folded, subtitle: when, drop: gDrop),
          );
        }
        if (folded) continue;
        BudgetTxItem? prev;
        for (final id in g.ids) {
          final t = byId[id]!;
          if (byDate &&
              (prev == null || budgetDate(prev.date) != budgetDate(t.date))) {
            entries.add(t.date);
          }
          entries.add(t);
          prev = t;
        }
      }
      // One list entry: a group header, a date heading or a transaction.
      Widget buildEntry(Object e) {
                                            if (e is _GroupEntry) {
                        final drop = e.drop;
                        final header = _GroupHeader(
                          entry: e,
                          base: base,
                          cols: cols,
                          showTotals: showTotals,
                          onToggle: () {
                            final n = ref.read(budgetTxCollapsedProvider.notifier);
                            final next = {...n.state};
                            if (!next.remove(e.group.key)) next.add(e.group.key);
                            n.state = next;
                          },
                        );
                        return drop == null
                            ? header
                            : _TxDropZone(
                                drop: drop,
                                accepts: (id) => _dropChanges(drop, byId[id]),
                                onDrop: (id) => _dropTx(id, drop, e.text),
                                child: header,
                              );
                      }
                      if (e is DateTime) {
                        return Padding(
                          padding: phone
                              ? const EdgeInsets.fromLTRB(18, 14, 16, 2)
                              : const EdgeInsets.fromLTRB(16, 12, 16, 2),
                          child: Text(
                            budgetDate(e) +
                                (e.isAfter(now) ? '  · planned' : ''),
                            style: phone
                                // A plain section header on the phone.
                                ? TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.4,
                                    color: context.glass.textSecondary,
                                  )
                                : const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        );
                      }
                      final t = e as BudgetTxItem;
                      final tile = _TransactionTile(
                        item: t,
                        category: cats[t.row.categoryId],
                        amounts: amounts[t.row.id]!,
                        balanceAfter: balanceAfter[t.row.id],
                        currency: accounts[t.row.accountCountId]?.currency,
                        useCurrency: accounts[t.row.accountUseId]?.currency,
                        useAccountIcon: accounts[t.row.accountUseId]?.icon,
                        hasUseAccount: accounts[t.row.accountUseId] != null,
                        base: base,
                        cols: cols,
                        phone: phone,
                        accountIcon: accounts[t.row.accountCountId]?.icon,
                        hasAccount: accounts[t.row.accountCountId] != null,
                        indent: tileIndent,
                      );
                      // Drag the row onto another group; dropping onto a row =
                      // onto its group.
                      final rowDrop = dropOfTx[t.row.id];
                      final dragged = _TxDragSource(
                        txId: t.row.id,
                        label: t.row.name.isEmpty
                            ? (cats[t.row.categoryId]?.name ?? 'Transaction')
                            : t.row.name,
                        phone: phone,
                        child: tile,
                      );
                      return rowDrop == null
                          ? dragged
                          : _TxDropZone(
                              drop: rowDrop,
                              accepts: (id) => _dropChanges(rowDrop, byId[id]),
                              onDrop: (id) => _dropTx(id, rowDrop, null),
                              child: dragged,
                            );
      }

      final totalsBlock = _TotalsBlock(
        key: const ValueKey('tx-totals'),
        title: 'Total (${items.length})',
        totals: overall,
        base: base,
        cols: cols,
        showTotals: showTotals,
        figures: showTotals ? figures : null,
      );
      // Phone: the card that opens the list.
      final phoneTotals = phone && items.isNotEmpty;
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: AppSearchField(
                    key: const ValueKey('budget-transactions-search'),
                    clearKey: const ValueKey('budget-transactions-search-clear'),
                    controller: _searchText,
                    focusNode: _searchFocus,
                    decoration: const InputDecoration(
                      hintText: 'Search by name, category or action',
                      prefixIcon: Icon(Icons.search),
                      isDense: true,
                    ),
                    onChanged: (v) =>
                        setState(() => _query = v.trim().toLowerCase()),
                  ),
                ),
                IconButton(
                  key: const ValueKey('tx-totals-toggle'),
                  isSelected: showTotals,
                  tooltip: showTotals ? 'Hide totals' : 'Show totals',
                  icon: const Icon(Icons.functions),
                  onPressed: () =>
                      setDevicePrefBool(ref, kTxTotalsPref, !showTotals),
                ),
                IconButton(
                  key: const ValueKey('tx-templates-toggle'),
                  isSelected: _showTemplates,
                  tooltip: _showTemplates
                      ? 'Hide transaction templates'
                      : 'Transaction templates',
                  icon: const Icon(Icons.bookmarks_outlined),
                  onPressed: () =>
                      setState(() => _showTemplates = !_showTemplates),
                ),
                IconButton(
                  key: const ValueKey('budget-tx-options-toggle'),
                  isSelected: _showOptions || optionsActive,
                  tooltip: _showOptions
                      ? 'Hide sort and filters'
                      : 'Sort and filters',
                  icon: const Icon(Icons.tune),
                  onPressed: () => setState(() => _showOptions = !_showOptions),
                ),
              ],
            ),
          ),
          if (_showTemplates) const TxTemplatesPanel(),
          if (_showOptions) const BudgetTxOptionsPanel(),
          // The total of everything the search and filters leave in the list.
          // Wide: fixed above the columns. Phone: the first row of the list (a
          // fixed card is a third of the screen and cut the scrolled group
          // headers off right under it).
          if (items.isNotEmpty && !phone)
            Padding(
              // The tile's card margin (12) + inner padding (16).
              padding: const EdgeInsets.fromLTRB(28, 4, 28, 4),
              child: totalsBlock,
            ),
          if (items.isNotEmpty && !phone) _TxColumnsHeader(cols: cols),
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Text(
                      view.transactions.isEmpty
                          ? 'No transactions yet.'
                          : 'No transaction matches.',
                    ),
                  )
                : CustomScrollView(
                    slivers: [
                      if (phoneTotals)
                        SliverToBoxAdapter(
                          child: _card(
                            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                            child: SizedBox(
                              width: double.infinity,
                              child: totalsBlock,
                            ),
                          ),
                        ),
                      // Group headers stay at the top while their group
                      // scrolls (day, then the action below it), so the list
                      // always shows which group the rows belong to.
                      ..._stickySlivers(
                        _entryTree(entries, singleLevelDates: grouped && !nestedMode),
                        buildEntry,
                      ),
                      const SliverPadding(padding: EdgeInsets.only(bottom: 88)),
                    ],
                  ),
          ),
        ],
      );
    }),
    );
  }

}

/// One list header and what sits under it until the next header of the same
/// or a higher level: rows and deeper headers.
class _EntryNode {
  _EntryNode(this.header, this.level);
  final Object? header;
  final int level;
  final List<Object> children = [];
}

/// Nests the flat Transactions entries: a header opens a node that holds
/// everything up to the next header of its level or above. Levels: a day group
/// 0 and its actions 1 (Date, then action); a group 0 and its date headings 1
/// (other groupings, by date); a date heading 0 (no grouping).
List<Object> _entryTree(
  List<Object> entries, {
  required bool singleLevelDates,
}) {
  int? levelOf(Object e) => switch (e) {
    _GroupEntry(:final nested) => nested ? 1 : 0,
    DateTime() => singleLevelDates ? 1 : 0,
    _ => null,
  };
  final roots = <Object>[];
  final stack = <_EntryNode>[];
  for (final e in entries) {
    final level = levelOf(e);
    if (level == null) {
      (stack.isEmpty ? roots : stack.last.children).add(e);
      continue;
    }
    while (stack.isNotEmpty && stack.last.level >= level) {
      stack.removeLast();
    }
    final node = _EntryNode(e, level);
    (stack.isEmpty ? roots : stack.last.children).add(node);
    stack.add(node);
  }
  return roots;
}

/// Slivers for [_entryTree]: each node is a group whose header is pinned while
/// the group is on screen (a nested header pins right under its parent's);
/// runs of rows are lazy lists. A pinned header paints its window of the page
/// background, so the rows scrolling under it stay hidden while it looks like
/// the page itself.
List<Widget> _stickySlivers(List<Object> items, Widget Function(Object) build) {
  final out = <Widget>[];
  final run = <Object>[];
  void flush() {
    if (run.isEmpty) return;
    final rows = List<Object>.of(run);
    run.clear();
    out.add(
      SliverList.builder(
        itemCount: rows.length,
        itemBuilder: (_, i) => build(rows[i]),
      ),
    );
  }

  for (final item in items) {
    if (item is! _EntryNode) {
      run.add(item);
      continue;
    }
    flush();
    out.add(
      SliverMainAxisGroup(
        slivers: [
          PinnedHeaderSliver(
            child: GlassSurface(
              radius: 0,
              shadow: false,
              windowOnly: true,
              child: build(item.header!),
            ),
          ),
          ..._stickySlivers(item.children, build),
        ],
      ),
    );
  }
  flush();
  return out;
}


/// Which of the three values (counting, interactional, main) are shown.
class _TxCols {
  const _TxCols(
    this.counting,
    this.interact,
    this.main, {
    this.rates = false,
    this.balance = false,
  });

  final bool counting;
  final bool interact;
  final bool main;

  /// The account's balance after each transaction (right of Main).
  final bool balance;

  /// The two rate columns (count, use) left of Categories: wide windows only.
  final bool rates;

  /// Width of the rate columns together (0 when hidden).
  double get ratesWidth => rates ? 2 * _kTxRateW : 0;

  @override
  bool operator ==(Object other) =>
      other is _TxCols &&
      other.counting == counting &&
      other.interact == interact &&
      other.main == main &&
      other.rates == rates &&
      other.balance == balance;

  @override
  int get hashCode => Object.hash(counting, interact, main, rates, balance);
}

/// Plan and fact of the period for the categories of the filtered list.
class _TxFigures {
  const _TxFigures(this.plan, this.fact);

  final double plan;
  final double fact;
}

/// Width of one value column on a wide window (header and tiles share it).
const double _kTxColW = 176;

/// Width of the clickable Categories column on a wide window.
const double _kTxCatW = 180;

/// Width of one rate column (count / use), and the window width from which
/// they are shown (the name column keeps ~300 px).
const double _kTxRateW = 76;
const double _kTxRatesMinWidth = 1250;

/// A wide window shows the Balance column from this width (four value
/// columns do not fit next to the names below it).
const double _kTxBalanceMinWidth = 1100;

/// A group header row of the Transactions list.
class _GroupEntry {
  const _GroupEntry(
    this.group,
    this.totals,
    this.folded, {
    this.subtitle,
    this.title,
    this.isDay = false,
    this.nested = false,
    this.actionId,
    this.drop,
  });

  /// What dropping a transaction on this header does (null = not a target).
  final TxDrop? drop;

  final TxGroup group;
  final TxTotals totals;
  final bool folded;

  /// Under the title (an action group: the action's date and time).
  final String? subtitle;

  /// Shown instead of the group's own title (a day: its date).
  final String? title;

  /// Date, then action: the day header and, under it, the action headers.
  final bool isDay;
  final bool nested;

  /// The action of an action header (open button and urgency); null = none.
  final String? actionId;

  String get text => title ?? group.title;
}

class _GroupHeader extends ConsumerWidget {
  const _GroupHeader({
    required this.entry,
    required this.base,
    required this.cols,
    required this.showTotals,
    required this.onToggle,
  });

  final _GroupEntry entry;
  final String base;
  final _TxCols cols;
  final bool showTotals;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final phone = usePhoneLayout(context);
    final scheme = Theme.of(context).colorScheme;
    final actionId = entry.actionId;
    // The open-action button and (when switched on in Budget settings) the
    // action's urgency, moved here from the tiles.
    final showUrgency = ref.watch(budgetShowUrgencyProvider);
    final urgency = ref.watch(
      actionUrgencyProvider.select(
        (m) => actionId == null || !showUrgency ? null : m[actionId],
      ),
    );
    final Widget? trailing = actionId == null
        ? null
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                key: ValueKey('budget-tx-action-$actionId'),
                tooltip: 'Open the action',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 32,
                  height: 28,
                ),
                icon: const Icon(Icons.bolt_outlined),
                onPressed: () => openActionById(context, ref, actionId),
              ),
              // A new transaction already linked to this action.
              IconButton(
                key: ValueKey('budget-tx-action-add-$actionId'),
                tooltip: 'Add transaction',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 32,
                  height: 28,
                ),
                // Not `add_card_outlined`: that glyph is missing from the
                // bundled icon font (renders blank).
                icon: const Icon(Icons.add),
                onPressed: () =>
                    BudgetTransactionDialog.show(context, actionId: actionId),
              ),
              if (urgency != null)
                ParamValue.urgency(
                  formatUrgency(urgency),
                  key: ValueKey('budget-tx-urgency-$actionId'),
                  size: 16,
                  color: scheme.onSurface,
                ),
            ],
          );
    final title = '${entry.text} (${entry.group.ids.length})';
    final titleStyle = TextStyle(
      fontWeight: FontWeight.w700,
      fontSize: entry.isDay && !phone ? 16 : null,
    );
    final indent = entry.nested ? 16.0 : 0.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(12 + indent, 14, 12, 4),
      child: InkWell(
        key: ValueKey('tx-group-header-${entry.group.key}'),
        borderRadius: BorderRadius.circular(12),
        onTap: onToggle,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: phone ? 4 : 16,
            vertical: 4,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                entry.folded ? Icons.chevron_right : Icons.expand_more,
                size: 20,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: phone
                    ? _TotalsBlock(
                        title: title,
                        titleTrailing: trailing,
                        subtitle: entry.subtitle,
                        totals: entry.totals,
                        base: base,
                        cols: cols,
                        showTotals: showTotals,
                        bold: true,
                      )
                    : _WideGroupRow(
                        title: title,
                        titleStyle: titleStyle,
                        trailing: trailing,
                        subtitle: entry.subtitle,
                        totals: entry.totals,
                        keyPrefix: 'tx-sum-${entry.group.key}',
                        base: base,
                        cols: cols,
                        showTotals: showTotals,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Wide window: the title (and its subtitle) on the left, the group's sums in
/// the three value columns, under the tiles' values.
class _WideGroupRow extends StatelessWidget {
  const _WideGroupRow({
    required this.title,
    required this.titleStyle,
    this.trailing,
    this.subtitle,
    required this.totals,
    required this.keyPrefix,
    required this.base,
    required this.cols,
    required this.showTotals,
  });

  final String title;
  final TextStyle titleStyle;
  final Widget? trailing;
  final String? subtitle;
  final TxTotals totals;
  final String keyPrefix;
  final String base;
  final _TxCols cols;
  final bool showTotals;

  @override
  Widget build(BuildContext context) {
    final small = TextStyle(
      fontSize: 12,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      title,
                      overflow: TextOverflow.ellipsis,
                      style: titleStyle,
                    ),
                  ),
                  ?trailing,
                ],
              ),
              if (subtitle != null)
                Text(
                  subtitle!,
                  key: const ValueKey('tx-group-date'),
                  style: small,
                ),
            ],
          ),
        ),
        if (showTotals) ...[
          SizedBox(width: 8 + cols.ratesWidth + _kTxCatW),
          _SumCells(
            totals: totals,
            cols: cols,
            base: base,
            keyPrefix: keyPrefix,
          ),
        ],
      ],
    );
  }
}

/// The three sums of a group (or the Total) in cells as wide as the tiles'
/// value columns, right-aligned: counting and interactional one line per
/// currency, main with a note when some amounts have no rate.
class _SumCells extends StatelessWidget {
  const _SumCells({
    required this.totals,
    required this.cols,
    required this.base,
    required this.keyPrefix,
  });

  final TxTotals totals;
  final _TxCols cols;
  final String base;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
      fontWeight: FontWeight.w600,
      fontSize: 13,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final small = TextStyle(
      fontSize: 11,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    List<String> perCurrency(Map<String, double> m) => m.isEmpty
        ? const ['—']
        : [
            for (final e in m.entries)
              '${budgetMoney(e.value, sign: true)} ${e.key}'.trim(),
          ];
    Widget cell(String id, List<String> lines, {String? note}) => SizedBox(
      width: _kTxColW,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < lines.length; i++)
            Text(
              lines[i],
              key: i == 0 ? ValueKey('$keyPrefix-$id') : null,
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          if (note != null) Text(note, style: small),
        ],
      ),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (cols.counting) cell('counting', perCurrency(totals.counting)),
        if (cols.interact) cell('interact', perCurrency(totals.interact)),
        if (cols.main)
          cell(
            'main',
            ['${budgetMoney(totals.base, sign: true)} $base'],
            note: totals.noBase > 0 ? '(${totals.noBase} without a rate)' : null,
          ),
        if (cols.balance)
          cell('balance', [
            for (final b in totals.balances)
              '${budgetMoney(b.balance)} ${b.currency}'.trim(),
            if (totals.balances.isEmpty) '—',
          ]),
      ],
    );
  }
}

/// A title and the chosen totals as separate labelled rows (counting and
/// interactional per currency, then the main currency with a note when some
/// amounts have no rate). The overall block also shows income / expense and the
/// period's plan and fact ([figures]).
class _TotalsBlock extends StatelessWidget {
  const _TotalsBlock({
    super.key,
    required this.title,
    this.subtitle,
    this.titleTrailing,
    required this.totals,
    required this.base,
    required this.cols,
    required this.showTotals,
    this.bold = false,
    this.figures,
  });

  final String title;

  /// Phone: after the title (an action header's open button and urgency).
  final Widget? titleTrailing;
  final String? subtitle;
  final TxTotals totals;
  final String base;
  final _TxCols cols;
  final bool showTotals;
  final bool bold;
  final _TxFigures? figures;

  static String _sums(Map<String, double> m) => [
    for (final e in m.entries)
      '${budgetMoney(e.value, sign: true)} ${e.key}'.trim(),
  ].join(', ');

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = TextStyle(fontSize: 12, color: scheme.onSurfaceVariant);
    final f = figures;
    if (usePhoneLayout(context)) {
      // Phone: the title, then the same values in a 2-column grid (long
      // currency lists take a full line).
      final tabular = small.copyWith(
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      final cells = <(bool, Widget)>[];
      void add(Widget label, String value, {bool full = false, Key? key}) =>
          cells.add((
            full,
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 22, child: label),
                Expanded(child: Text(value, key: key, style: tabular)),
              ],
            ),
          ));
      if (showTotals) {
        if (cols.counting) {
          add(
            const TxValueIcon(TxValue.counting, size: 16),
            _sums(totals.counting),
            full: true,
          );
        }
        if (cols.interact) {
          add(
            const TxValueIcon(TxValue.interactional, size: 16),
            totals.interact.isEmpty ? '—' : _sums(totals.interact),
            full: true,
          );
        }
        if (cols.main) {
          add(
            const TxValueIcon(TxValue.main, size: 16),
            '${budgetMoney(totals.base, sign: true)} $base'
            '${totals.noBase > 0 ? ' (${totals.noBase} without a rate)' : ''}',
            full: true,
          );
        }
        if (cols.balance && totals.balances.isNotEmpty) {
          add(
            const TxValueIcon(TxValue.balance, size: 16),
            [
              for (final b in totals.balances)
                '${budgetMoney(b.balance)} ${b.currency}'.trim(),
            ].join(', '),
            full: true,
          );
        }
        if (f != null) {
          add(
            const IncomeExpenseIcon(true),
            '${budgetMoney(totals.income, sign: true)} $base',
          );
          add(
            const IncomeExpenseIcon(false),
            '${budgetMoney(totals.expense, sign: true)} $base',
          );
          add(
            const ParamIcon(Param.plan, size: 16, tapToShow: true),
            '${budgetMoney(f.plan, sign: true)} $base',
            key: const ValueKey('tx-totals-plan'),
          );
          add(
            const ParamIcon(Param.actual, size: 16, tapToShow: true),
            '${budgetMoney(f.fact, sign: true)} $base',
            key: const ValueKey('tx-totals-fact'),
          );
        }
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  title,
                  style: TextStyle(
                    fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
                  ),
                ),
              ),
              ?titleTrailing,
            ],
          ),
          if (subtitle != null)
            Text(
              subtitle!,
              key: const ValueKey('tx-group-date'),
              style: small,
            ),
          if (cells.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: LayoutBuilder(
                builder: (context, c) => Wrap(
                  spacing: 12,
                  runSpacing: 3,
                  children: [
                    for (final (full, w) in cells)
                      SizedBox(
                        width: full ? c.maxWidth : (c.maxWidth - 12) / 2,
                        child: w,
                      ),
                  ],
                ),
              ),
            ),
        ],
      );
    }
    // Wide: the title with one small line of income / expense / plan / fact,
    // and the three sums in the value columns.
    Widget figure(Widget icon, String value, {Key? key}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        icon,
        const SizedBox(width: 4),
        Text(value, key: key, style: small),
      ],
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
                ),
              ),
              if (subtitle != null)
                Text(
                  subtitle!,
                  key: const ValueKey('tx-group-date'),
                  style: small,
                ),
              if (showTotals && f != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Wrap(
                    spacing: 16,
                    runSpacing: 2,
                    children: [
                      figure(
                        const IncomeExpenseIcon(true),
                        '${budgetMoney(totals.income, sign: true)} $base',
                      ),
                      figure(
                        const IncomeExpenseIcon(false),
                        '${budgetMoney(totals.expense, sign: true)} $base',
                      ),
                      figure(
                        const ParamIcon(Param.plan, size: 16, tapToShow: true),
                        '${budgetMoney(f.plan, sign: true)} $base',
                        key: const ValueKey('tx-totals-plan'),
                      ),
                      figure(
                        const ParamIcon(Param.actual, size: 16, tapToShow: true),
                        '${budgetMoney(f.fact, sign: true)} $base',
                        key: const ValueKey('tx-totals-fact'),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (showTotals) ...[
          SizedBox(width: 8 + cols.ratesWidth + _kTxCatW),
          _SumCells(
            totals: totals,
            cols: cols,
            base: base,
            keyPrefix: 'tx-sum-total',
          ),
        ],
      ],
    );
  }
}

/// The column names above the list (wide windows; a phone labels each value).
class _TxColumnsHeader extends StatelessWidget {
  const _TxColumnsHeader({required this.cols});

  final _TxCols cols;

  @override
  Widget build(BuildContext context) {
    Widget cell(TxValue v) => SizedBox(
      width: _kTxColW,
      child: Align(alignment: Alignment.centerRight, child: TxValueIcon(v)),
    );
    final small = TextStyle(
      fontSize: 12,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    // "Rate" + the value's icon (count / use), right-aligned over the numbers.
    Widget rateCell(TxValue v, String key) => SizedBox(
      key: ValueKey(key),
      width: _kTxRateW,
      child: Padding(
        padding: const EdgeInsets.only(right: 12),
        // Shrinks rather than overflows when the font is wider than usual.
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Rate ', style: small),
              TxValueIcon(v),
            ],
          ),
        ),
      ),
    );
    return Padding(
      // The tile's card margin (12) + its inner right padding (16).
      padding: const EdgeInsets.fromLTRB(28, 4, 28, 0),
      child: Row(
        children: [
          const Spacer(),
          if (cols.rates) ...[
            rateCell(TxValue.counting, 'tx-col-rate-count'),
            rateCell(TxValue.interactional, 'tx-col-rate-use'),
          ],
          SizedBox(
            width: _kTxCatW,
            child: Text(
              'Categories',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (cols.counting) cell(TxValue.counting),
          if (cols.interact) cell(TxValue.interactional),
          if (cols.main) cell(TxValue.main),
          if (cols.balance) cell(TxValue.balance),
        ],
      ),
    );
  }
}

class _TransactionTile extends ConsumerWidget {
  const _TransactionTile({
    required this.item,
    required this.category,
    required this.amounts,
    this.balanceAfter,
    required this.currency,
    this.useCurrency,
    this.useAccountIcon,
    this.hasUseAccount = false,
    required this.base,
    required this.cols,
    required this.phone,
    this.accountIcon,
    this.hasAccount = false,
    this.indent = 0,
  });

  /// Extra LEFT margin under a group header (the right edge, and with it the
  /// value columns, stays where it is).
  final double indent;

  final BudgetTxItem item;
  final BudgetCategory? category;
  final TxAmounts amounts;

  /// The use account's balance right after this transaction (its currency
  /// is [useCurrency]); null = no account or no rate.
  final double? balanceAfter;
  final String? currency;
  final String? useCurrency;

  /// The USE account's picture (null = none) and whether there is one.
  final String? useAccountIcon;
  final bool hasUseAccount;
  final String base;
  final _TxCols cols;
  final bool phone;

  /// The counting account's picture (null = none) and whether there is an
  /// account at all (no account = no icon shown).
  final String? accountIcon;
  final bool hasAccount;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = item.row;
    final scheme = Theme.of(context).colorScheme;
    final detail = t.isAmount
        ? null
        : '${budgetNumber(t.quantity)} × ${budgetNumber(t.unitPrice)}';
    // A stored rate (count / use) in its own column; "—" = none.
    Widget rateCell(double? rate, String key) => SizedBox(
      width: _kTxRateW,
      child: Padding(
        padding: const EdgeInsets.only(right: 12),
        child: Text(
          rate == null || !(rate > 0) ? '—' : budgetNumber(rate),
          key: ValueKey(key),
          textAlign: TextAlign.right,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
        ),
      ),
    );
    // Urgency of the related action: the tile takes its colour from the scale
    // (white when that action has no direction; plain without an action), and
    // the number + open button sit on the action's header.
    // Hidden unless switched on in Budget settings.
    final showUrgency = ref.watch(budgetShowUrgencyProvider);
    final actionId = showUrgency ? t.actionId : null;
    final urgency = ref.watch(
      actionUrgencyProvider.select((m) => actionId == null ? null : m[actionId]),
    );
    final unlinked = ref.watch(
      actionsWithDirectionsProvider.select(
        (s) => actionId != null && s != null && !s.contains(actionId),
      ),
    );
    final tint = _urgencyTint(context, urgency: urgency, unlinked: unlinked);
    final fg = tint?.fg;

    // The three values. The counting one keeps its sign colour (red / green)
    // unless the tile is tinted (then the text colour, to stay readable).
    final countColor = fg ?? (amounts.count < 0 ? scheme.error : Colors.green);
    String money(double? v, String cur) =>
        v == null ? '—' : '${budgetMoney(v, sign: true)} $cur'.trim();
    final countText = money(amounts.count, currency ?? '');
    final interactText = useCurrency == null
        ? '—'
        : money(amounts.interact, useCurrency!);
    final mainText = money(amounts.base, base);
    final balanceText = balanceAfter == null || useCurrency == null
        ? '—'
        : '${budgetMoney(balanceAfter!)} $useCurrency'.trim();
    final valueStyle = TextStyle(
      fontWeight: FontWeight.w600,
      color: fg,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    Widget wideCell(String text, {Color? color, Widget? leading}) => SizedBox(
      width: _kTxColW,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (leading != null) ...[leading, const SizedBox(width: 4)],
          Flexible(
            child: Text(
              text,
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
              style: valueStyle.copyWith(color: color ?? fg),
            ),
          ),
        ],
      ),
    );
    Widget phoneLine(
      TxValue label,
      String text, {
      Color? color,
      Widget? leading,
    }) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        TxValueIcon(
          label,
          size: 14,
          color: (fg ?? scheme.onSurface).withValues(alpha: 0.65),
        ),
        const SizedBox(width: 4),
        if (leading != null) ...[leading, const SizedBox(width: 3)],
        Text(text, style: valueStyle.copyWith(color: color ?? fg, fontSize: 12.5)),
      ],
    );

    final accountLeading = hasAccount
        ? AccountIcon(icon: accountIcon, size: 18)
        : null;
    final useLeading = hasUseAccount
        ? AccountIcon(icon: useAccountIcon, size: 18)
        : null;
    final Widget values = phone
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (cols.counting)
                phoneLine(
                  TxValue.counting,
                  countText,
                  color: countColor,
                  leading: accountLeading,
                ),
              if (cols.interact)
                phoneLine(
                  TxValue.interactional,
                  interactText,
                  leading: useLeading,
                ),
              if (cols.main) phoneLine(TxValue.main, mainText),
              if (cols.balance)
                KeyedSubtree(
                  key: ValueKey('budget-tx-balance-${t.id}'),
                  child: phoneLine(TxValue.balance, balanceText),
                ),
            ],
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (cols.counting)
                wideCell(countText, color: countColor, leading: accountLeading),
              if (cols.interact) wideCell(interactText, leading: useLeading),
              if (cols.main) wideCell(mainText),
              if (cols.balance)
                KeyedSubtree(
                  key: ValueKey('budget-tx-balance-${t.id}'),
                  child: wideCell(balanceText),
                ),
            ],
          );

    final dim = TextStyle(fontSize: 12.5, color: fg ?? scheme.onSurfaceVariant);
    // The categories icon and name; a click opens the category's edit dialog
    // (the rest of the tile opens the transaction). No category: plain text.
    final cat = category;
    final categoryRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ParamIcon(Param.categories, size: 14, tooltip: false, color: fg),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            cat?.name ?? 'No category',
            overflow: TextOverflow.ellipsis,
            style: dim,
          ),
        ),
      ],
    );
    final Widget categoryWidget = cat == null
        ? KeyedSubtree(
            key: ValueKey('budget-tx-category-${t.id}'),
            child: categoryRow,
          )
        : InkWell(
            key: ValueKey('budget-tx-category-${t.id}'),
            borderRadius: BorderRadius.circular(6),
            onTap: () => BudgetCategoryDialog.show(context, existing: cat),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: categoryRow,
            ),
          );
    final card = _card(
      padding: EdgeInsets.zero,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tint?.bg,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey('budget-tx-${t.id}'),
            borderRadius: BorderRadius.circular(16),
            onTap: () => BudgetTransactionDialog.show(context, existing: item),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Line 1: the transaction's own name.
                        t.name.isEmpty
                            ? Text(
                                'No name',
                                style: TextStyle(color: scheme.onSurfaceVariant),
                              )
                            : Text(
                                t.name,
                                style: phone
                                    ? TextStyle(
                                        color: fg,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                      )
                                    : TextStyle(color: fg),
                              ),
                        // Phone, line 2: the category (wide: its own column)
                        // and quantity x price.
                        if (phone)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(child: categoryWidget),
                              if (detail != null)
                                Flexible(
                                  child: Text(
                                    ' · $detail',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: dim,
                                  ),
                                ),
                            ],
                          ),
                        // Line 3: quantity x price.
                        if (!phone && detail != null) Text(detail, style: dim),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (!phone && cols.rates) ...[
                    rateCell(t.rateCount, 'tx-rate-count-${t.id}'),
                    rateCell(t.rateInteract, 'tx-rate-use-${t.id}'),
                  ],
                  if (!phone) SizedBox(width: _kTxCatW, child: Align(
                    alignment: Alignment.centerLeft,
                    child: categoryWidget,
                  )),
                  values,
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return indent > 0
        ? Padding(padding: EdgeInsets.only(left: indent), child: card)
        : card;
  }
}

// ---- accounts ---------------------------------------------------------------

/// Fiat balances with two decimals; crypto-like currencies (tiny rate per base
/// unit) keep their precision instead of rounding to 0.00.
String _balanceText(double amount, double rateToBase) =>
    rateToBase > 0.5 ? budgetMoney(amount) : budgetNumber(amount);

class _AccountsView extends ConsumerWidget {
  const _AccountsView();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sort = ref.watch(budgetAccountSortProvider);
    return SavedViewsDefaultLoader(
      hooks: accountViewHooks(ref),
      child: _loading(ref.watch(budgetViewProvider), (view) {
      final base = view.settings.baseCurrency;
      if (view.accounts.isEmpty) {
        return const Center(child: Text('No accounts yet.'));
      }
      final byId = {for (final a in view.accounts) a.id: a};
      double balanceOf(BudgetAccount a) =>
          view.balances[a.id]?.amount ?? a.openingBalance;
      final ordered = sortAccounts([
        for (final a in view.accounts)
          AccountSortInput(
            id: a.id,
            name: a.name,
            type: a.type,
            rate: a.rateToBase,
            balance: balanceOf(a),
            mainBalance: accountMainBalance(balanceOf(a), a.rateToBase),
          ),
      ], sort);

      void setSort(List<AccountSortKey> v) =>
          ref.read(budgetAccountSortProvider.notifier).state = v;
      final remaining = <SortOption>[
        for (final f in AccountSortField.values)
          if (!sort.any((k) => k.field == f)) (f.name, f.label, null),
      ];

      Widget figure(String label, String value, {Key? key, bool end = false}) =>
          Column(
        crossAxisAlignment:
            end ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodySmall),
          Text(
            value,
            key: key,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
          ),
        ],
      );

      return ListView(
        padding: const EdgeInsets.only(top: 8, bottom: 88),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: SortChipsRow(
              keyPrefix: 'account-sort',
              chips: [
                for (final k in sort)
                  SortChipData(
                    k.field.name,
                    k.field.label,
                    ascending: k.ascending,
                  ),
              ],
              addOptions: remaining,
              onToggle: (i) => setSort([
                for (var j = 0; j < sort.length; j++)
                  if (j == i) sort[j].toggled() else sort[j],
              ]),
              onRemove: (i) => setSort([...sort]..removeAt(i)),
              onMove: (from, to) {
                if (from == to) return;
                final list = [...sort];
                list.insert(to, list.removeAt(from));
                setSort(list);
              },
              onAdd: (id) => setSort([
                ...sort,
                AccountSortKey(AccountSortField.values.byName(id)),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: SavedViewsBar(hooks: accountViewHooks(ref)),
          ),
          for (final item in ordered)
            Builder(
              builder: (context) {
                final a = byId[item.id]!;
                final incomplete = view.balances[a.id]?.incomplete ?? false;
                if (usePhoneLayout(context)) {
                  return _phoneAccountCard(
                    context,
                    a: a,
                    item: item,
                    base: base,
                    incomplete: incomplete,
                  );
                }
                return _card(
                  padding: EdgeInsets.zero,
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      key: ValueKey('budget-account-${a.id}'),
                      borderRadius: BorderRadius.circular(16),
                      onTap: () =>
                          BudgetAccountDialog.show(context, existing: a),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 4, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // The parameters sit on top, over the balances.
                            Row(
                              children: [
                                AccountIcon(
                                  key: ValueKey('budget-account-icon-${a.id}'),
                                  icon: a.icon,
                                  size: 36,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        a.name,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.titleMedium,
                                      ),
                                      Text(
                                        [
                                          if (a.type != null &&
                                              a.type!.trim().isNotEmpty)
                                            a.type!,
                                          a.currency,
                                          '${budgetNumber(a.rateToBase)} per 1 $base',
                                        ].join(' · '),
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            // The balances sit in the bottom-right corner.
                            Padding(
                              padding: const EdgeInsets.only(right: 12),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  if (incomplete)
                                    const Padding(
                                      padding: EdgeInsets.only(right: 12),
                                      child: Tooltip(
                                        message:
                                            'Some transactions have no rate and are left out.',
                                        child: Icon(
                                          Icons.warning_amber_rounded,
                                          size: 18,
                                        ),
                                      ),
                                    ),
                                  if (usePhoneLayout(context))
                                    // Phone: the MAIN-currency balance (star)
                                    // over the account's own, right-aligned in
                                    // the bottom-right corner.
                                    Flexible(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              const TxValueIcon(
                                                TxValue.main,
                                                size: 16,
                                              ),
                                              const SizedBox(width: 4),
                                              Flexible(
                                                child: Text(
                                                  item.mainBalance == null
                                                      ? '—'
                                                      : '${budgetMoney(item.mainBalance!)} $base',
                                                  key: ValueKey(
                                                    'budget-main-balance-${a.id}',
                                                  ),
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w700,
                                                    fontSize: 16,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            '${_balanceText(item.balance, a.rateToBase)} ${a.currency}',
                                            key: ValueKey(
                                              'budget-balance-${a.id}',
                                            ),
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w700,
                                              fontSize: 16,
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  else ...[
                                    Flexible(
                                      child: figure(
                                        'Balance',
                                        '${_balanceText(item.balance, a.rateToBase)} ${a.currency}',
                                        key: ValueKey('budget-balance-${a.id}'),
                                        end: true,
                                      ),
                                    ),
                                    const SizedBox(width: 24),
                                    Flexible(
                                      child: figure(
                                        'Main ($base)',
                                        item.mainBalance == null
                                            ? '—'
                                            : '${budgetMoney(item.mainBalance!)} $base',
                                        key: ValueKey(
                                          'budget-main-balance-${a.id}',
                                        ),
                                        end: true,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      );
    }),
    );
  }
}

/// Phone account card: icon tile, name with "type · currency · rate" under it,
/// and the balances right-aligned in the same row (main currency over own).
Widget _phoneAccountCard(
  BuildContext context, {
  required BudgetAccount a,
  required AccountSortInput item,
  required String base,
  required bool incomplete,
}) {
  final theme = Theme.of(context);
  final g = context.glass;
  const figure = TextStyle(
    fontWeight: FontWeight.w700,
    fontSize: 15,
    fontFeatures: [FontFeature.tabularFigures()],
  );
  return _card(
    padding: EdgeInsets.zero,
    child: Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: ValueKey('budget-account-${a.id}'),
        borderRadius: BorderRadius.circular(16),
        onTap: () => BudgetAccountDialog.show(context, existing: a),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 14, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              AccountIcon(
                key: ValueKey('budget-account-icon-${a.id}'),
                icon: a.icon,
                size: 36,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      a.name,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (a.type != null && a.type!.trim().isNotEmpty)
                          a.type!,
                        a.currency,
                        '${budgetNumber(a.rateToBase)} per 1 $base',
                      ].join(' · '),
                      style: TextStyle(fontSize: 12, color: g.textSecondary),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (incomplete)
                          const Padding(
                            padding: EdgeInsets.only(right: 4),
                            child: Tooltip(
                              message:
                                  'Some transactions have no rate and are left out.',
                              child: Icon(Icons.warning_amber_rounded, size: 16),
                            ),
                          ),
                        const TxValueIcon(TxValue.main, size: 14),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            item.mainBalance == null
                                ? '—'
                                : '${budgetMoney(item.mainBalance!)} $base',
                            key: ValueKey('budget-main-balance-${a.id}'),
                            style: figure,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_balanceText(item.balance, a.rateToBase)} ${a.currency}',
                      key: ValueKey('budget-balance-${a.id}'),
                      style: figure.copyWith(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: g.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// A transaction row that can be dragged onto another group: press and drag
/// with the mouse, long-press on a phone (a plain tap still opens it). Near
/// the top or bottom edge of the list the list scrolls, so far groups can be
/// reached.
class _TxDragSource extends StatelessWidget {
  const _TxDragSource({
    required this.txId,
    required this.label,
    required this.phone,
    required this.child,
  });

  final String txId;
  final String label;
  final bool phone;
  final Widget child;

  static const _edge = 56.0;
  static const _step = 14.0;

  void _autoScroll(BuildContext context, DragUpdateDetails d) {
    final scrollable = Scrollable.maybeOf(context);
    final box = scrollable?.context.findRenderObject();
    if (scrollable == null || box is! RenderBox || !box.attached) return;
    final top = box.localToGlobal(Offset.zero).dy;
    final bottom = top + box.size.height;
    final y = d.globalPosition.dy;
    final pos = scrollable.position;
    double? to;
    if (y < top + _edge) to = pos.pixels - _step;
    if (y > bottom - _edge) to = pos.pixels + _step;
    if (to == null) return;
    pos.jumpTo(to.clamp(pos.minScrollExtent, pos.maxScrollExtent));
  }

  @override
  Widget build(BuildContext context) {
    final feedback = Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Text(label, style: const TextStyle(fontSize: 14)),
      ),
    );
    final ghost = Opacity(opacity: 0.4, child: child);
    void onUpdate(DragUpdateDetails d) => _autoScroll(context, d);
    return phone
        ? LongPressDraggable<String>(
            key: ValueKey('budget-tx-drag-$txId'),
            data: txId,
            feedback: feedback,
            childWhenDragging: ghost,
            onDragUpdate: onUpdate,
            child: child,
          )
        : Draggable<String>(
            key: ValueKey('budget-tx-drag-$txId'),
            data: txId,
            feedback: feedback,
            childWhenDragging: ghost,
            onDragUpdate: onUpdate,
            child: child,
          );
  }
}

/// A group header or a row of that group, as a drop target: it lights up
/// while a transaction it can take is over it ([accepts]: the move changes
/// something) and hands it to [onDrop].
class _TxDropZone extends StatelessWidget {
  const _TxDropZone({
    required this.drop,
    required this.accepts,
    required this.onDrop,
    required this.child,
  });

  final TxDrop drop;
  final bool Function(String txId) accepts;
  final void Function(String txId) onDrop;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DragTarget<String>(
      onWillAcceptWithDetails: (d) => accepts(d.data),
      onAcceptWithDetails: (d) => onDrop(d.data),
      builder: (context, candidates, _) => candidates.isEmpty
          ? child
          : DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.10),
                border: Border.all(color: scheme.primary, width: 2),
                borderRadius: BorderRadius.circular(14),
              ),
              child: child,
            ),
    );
  }
}
