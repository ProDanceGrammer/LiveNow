import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../domain/people_rules.dart';
import '../../domain/people_service.dart';
import '../layout.dart';
import '../open_entity.dart';
import '../people_providers.dart';
import '../providers.dart' show actionServiceProvider, databaseProvider;
import '../saved_view_hooks.dart';
import '../saved_views_bar.dart' show SavedViewsBar, SavedViewsDefaultLoader;
import '../search_targets.dart';
import '../time_format.dart' show formatDate, twoDigits, wallFromUtc;
import '../urgency_colors.dart';
import '../widgets/app_search_field.dart';
import '../widgets/app_toast.dart';
import '../widgets/glass.dart';
import '../widgets/people_lists_dialogs.dart';
import '../widgets/person_dialog.dart';
import '../widgets/person_icon.dart';
import '../widgets/sort_chips.dart';

/// The People section: who to keep in touch with (a birthday AND a closeness)
/// and everybody else, with the actions you can create for each person.
class PeopleScreen extends ConsumerStatefulWidget {
  const PeopleScreen({super.key});

  @override
  ConsumerState<PeopleScreen> createState() => _PeopleScreenState();
}

class _PeopleScreenState extends ConsumerState<PeopleScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  final _visited = <PeopleTab>{PeopleTab.keep};

  @override
  void initState() {
    super.initState();
    _tabs = TabController(
      length: PeopleTab.values.length,
      vsync: this,
      animationDuration: Duration.zero,
    )..addListener(() => setState(() => _visited.add(_current)));
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  PeopleTab get _current => PeopleTab.values[_tabs.index];

  @override
  Widget build(BuildContext context) {
    final tab = _current;
    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: GlassSurface(
              radius: 20,
              shadow: false,
              blurWindow: false,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: TabBar(
                  key: const ValueKey('people-switch'),
                  controller: _tabs,
                  splashFactory: NoSplash.splashFactory,
                  tabs: [
                    Tab(
                      key: const ValueKey('people-tab-keep'),
                      text: PeopleTab.keep.label,
                    ),
                    Tab(
                      key: const ValueKey('people-tab-all'),
                      text: PeopleTab.all.label,
                    ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                for (final t in PeopleTab.values)
                  if (_visited.contains(t) || t == tab)
                    Visibility(
                      key: ValueKey('people-view-${t.name}'),
                      visible: t == tab,
                      maintainState: true,
                      child: ExcludeFocus(
                        excluding: t != tab,
                        child: _PeopleList(tab: t),
                      ),
                    ),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        heroTag: null,
        key: const ValueKey('people-new'),
        tooltip: 'New person',
        onPressed: () => PersonDialog.show(context),
        child: const Icon(Icons.add),
      ),
    );
  }
}

// ---- one list --------------------------------------------------------------

const double _kMinWideWidth = 1040;

class _PeopleList extends ConsumerStatefulWidget {
  const _PeopleList({required this.tab});

  final PeopleTab tab;

  @override
  ConsumerState<_PeopleList> createState() => _PeopleListState();
}

class _PeopleListState extends ConsumerState<_PeopleList>
    with SearchTargetState<_PeopleList> {
  final _searchText = TextEditingController();
  final _searchFocus = FocusNode();
  String _query = '';
  bool _showOptions = false;

  @override
  void initState() {
    super.initState();
    registerSearchTarget();
  }

  @override
  void openSearch() => focusSearchField(_searchFocus, _searchText);

  @override
  void dispose() {
    unregisterSearchTarget();
    _searchText.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  // ---- actions the icons create ---------------------------------------------

  Future<String> _nameOf(String actionId) async {
    final db = ref.read(databaseProvider);
    final row = await (db.select(
      db.actionsTable,
    )..where((t) => t.id.equals(actionId))).getSingleOrNull();
    return row?.name ?? 'action';
  }

  /// Toast "[leading]"name"" with the name opening the action and Undo
  /// deleting every id in [ids] (like the Templates buttons).
  Future<void> _created(
    String leading,
    String shownId,
    List<String> ids,
    OverlayState overlay,
  ) async {
    final actions = ref.read(actionServiceProvider);
    final name = await _nameOf(shownId);
    showAppToast(
      overlay,
      leading: '$leading"',
      name: name,
      trailing: '"',
      onNameTap: () {
        if (mounted) openActionById(context, ref, shownId);
      },
      actionLabel: 'Undo',
      onAction: () async {
        for (final id in ids) {
          await actions.deleteAction(id);
        }
      },
    );
  }

  Future<void> _run(
    Future<void> Function(PeopleService service, OverlayState overlay) body,
  ) async {
    final overlay = rootOverlayOf(context);
    final service = ref.read(peopleServiceProvider);
    try {
      await body(service, overlay);
    } on PersonBirthdayMissingException catch (e) {
      showInfoToast(overlay, '$e');
    }
  }

  Future<void> _schedule(PersonRow r) => _run((s, overlay) async {
    final id = await s.scheduleInteraction(r.id, DateTime.now().toUtc());
    await _created('Scheduled ', id, [id], overlay);
  });

  Future<void> _start(PersonRow r) => _run((s, overlay) async {
    final id = await s.startInteraction(r.id, DateTime.now().toUtc());
    await _created('Started ', id, [id], overlay);
  });

  Future<void> _end(PersonRow r) => _run((s, overlay) async {
    final id = await s.endInteraction(r.id, DateTime.now().toUtc());
    await _created('Finished ', id, [id], overlay);
  });

  Future<void> _birthday(PersonRow r) => _run((s, overlay) async {
    final res = await s.scheduleBirthday(r.id, DateTime.now().toUtc());
    await _created('Scheduled ', res.birthdayId, [
      res.birthdayId,
      ?res.giftId,
    ], overlay);
  });

  // ---- build ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final tab = widget.tab;
    final view = ref.watch(peopleViewProvider(tab));
    final rowsAsync = ref.watch(peopleRowsProvider);
    final people = {
      for (final p in ref.watch(peopleProvider).value ?? const <Person>[])
        p.id: p,
    };
    final closeness = {
      for (final c in ref.watch(peopleClosenessProvider).value ?? const [])
        c.id: c,
    };
    final frequencies = {
      for (final f in ref.watch(peopleFrequenciesProvider).value ?? const [])
        f.id: f,
    };
    final phone = usePhoneLayout(context);

    final all = rowsAsync.value ?? const <PersonRow>[];
    final base = tab == PeopleTab.keep ? all.where(inKeepInTouch) : all;
    final f = view.filter;
    final rows = applyPeopleView(
      base,
      filter: PeopleFilter(
        closenessIds: f.closenessIds,
        frequencyIds: f.frequencyIds,
        overdueOnly: f.overdueOnly,
        birthdayScheduled: f.birthdayScheduled,
        search: _query,
      ),
      sort: view.sort,
      ascending: view.ascending,
    );

    Widget body;
    if (rowsAsync.isLoading && rowsAsync.value == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (rows.isEmpty) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            key: const ValueKey('people-empty'),
            textAlign: TextAlign.center,
            base.isEmpty
                ? (tab == PeopleTab.keep
                      ? 'Nobody to keep in touch with yet. A person shows here '
                            'once they have a birthday and a closeness. Add one '
                            'with the + button.'
                      : 'No people yet. Add one with the + button.')
                : 'Nobody matches the search or the filters.',
          ),
        ),
      );
    } else if (phone) {
      body = ListView.builder(
        padding: const EdgeInsets.only(bottom: 88),
        itemCount: rows.length,
        itemBuilder: (_, i) => _PhoneRow(
          row: rows[i],
          person: people[rows[i].id],
          closeness: closeness[rows[i].closenessId],
          frequency: frequencies[rows[i].frequencyId],
          onSchedule: _schedule,
          onStart: _start,
          onEnd: _end,
          onBirthday: _birthday,
        ),
      );
    } else {
      Widget list(double width) => SizedBox(
        width: width,
        child: Column(
          children: [
            const _HeaderRow(),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.only(bottom: 88),
                itemCount: rows.length,
                itemBuilder: (_, i) => _WideRow(
                  row: rows[i],
                  person: people[rows[i].id],
                  closeness: closeness[rows[i].closenessId],
                  frequency: frequencies[rows[i].frequencyId],
                  onSchedule: _schedule,
                  onStart: _start,
                  onEnd: _end,
                  onBirthday: _birthday,
                ),
              ),
            ),
          ],
        ),
      );
      body = LayoutBuilder(
        builder: (context, box) => box.maxWidth >= _kMinWideWidth
            ? list(box.maxWidth)
            : SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: list(_kMinWideWidth),
              ),
      );
    }

    final optionsActive = !view.isDefault;
    return SavedViewsDefaultLoader(
      hooks: peopleViewHooks(ref, tab),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: AppSearchField(
                    key: ValueKey('people-search-${tab.name}'),
                    controller: _searchText,
                    focusNode: _searchFocus,
                    decoration: const InputDecoration(
                      hintText: 'Search people',
                      prefixIcon: Icon(Icons.search),
                      isDense: true,
                    ),
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  key: ValueKey('people-options-${tab.name}'),
                  tooltip: 'Sort and filters',
                  isSelected: _showOptions || optionsActive,
                  icon: const Icon(Icons.tune),
                  onPressed: () => setState(() => _showOptions = !_showOptions),
                ),
              ],
            ),
          ),
          if (_showOptions) PeopleOptionsPanel(tab: tab),
          Expanded(child: body),
        ],
      ),
    );
  }
}

// ---- options panel ---------------------------------------------------------

/// Saved views, sort and filters of one People view.
class PeopleOptionsPanel extends ConsumerWidget {
  const PeopleOptionsPanel({super.key, required this.tab});

  final PeopleTab tab;

  static const _sortLabels = {
    PeopleSort.name: 'Name',
    PeopleSort.closeness: 'Closeness',
    PeopleSort.frequency: 'Contact every',
    PeopleSort.lastContact: 'Last contact',
    PeopleSort.daysToNext: 'Days to next',
    PeopleSort.nextBirthday: 'Birthday',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = peopleViewProvider(tab);
    final view = ref.watch(provider);
    final levels = ref.watch(peopleClosenessProvider).value ?? const [];
    final freqs = ref.watch(peopleFrequenciesProvider).value ?? const [];
    final theme = Theme.of(context);
    final f = view.filter;

    void setView(PeopleViewState v) => ref.read(provider.notifier).state = v;
    void setFilter(PeopleFilter n) => setView(view.copyWith(filter: n));
    PeopleFilter filter({
      Set<String>? closenessIds,
      Set<String>? frequencyIds,
      bool? overdueOnly,
      Object? birthdayScheduled = _keep,
    }) => PeopleFilter(
      closenessIds: closenessIds ?? f.closenessIds,
      frequencyIds: frequencyIds ?? f.frequencyIds,
      overdueOnly: overdueOnly ?? f.overdueOnly,
      birthdayScheduled: identical(birthdayScheduled, _keep)
          ? f.birthdayScheduled
          : birthdayScheduled as bool?,
    );

    Set<String> toggled(Set<String> s, String id, bool on) =>
        on ? {...s, id} : ({...s}..remove(id));

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: GlassSurface(
        radius: 16,
        shadow: false,
        blurWindow: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.min(380, MediaQuery.sizeOf(context).height * 0.5),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SavedViewsBar(hooks: peopleViewHooks(ref, tab)),
                const SizedBox(height: 12),
                SortChipsRow(
                  keyPrefix: 'people-sort',
                  chips: [
                    SortChipData(
                      view.sort.name,
                      _sortLabels[view.sort]!,
                      ascending: view.ascending,
                    ),
                  ],
                  // One level: choosing another field replaces it.
                  addOptions: [
                    for (final s in PeopleSort.values)
                      if (s != view.sort) (s.name, _sortLabels[s]!, null),
                  ],
                  onToggle: (_) =>
                      setView(view.copyWith(ascending: !view.ascending)),
                  onRemove: (_) => setView(
                    view.copyWith(sort: PeopleSort.name, ascending: true),
                  ),
                  onMove: (_, _) {},
                  onAdd: (id) => setView(
                    view.copyWith(
                      sort: PeopleSort.values.byName(id),
                      ascending: true,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text('Filters', style: theme.textTheme.titleSmall),
                    const Spacer(),
                    if (view.filterActive)
                      TextButton(
                        key: const ValueKey('people-filters-reset'),
                        onPressed: () => setFilter(const PeopleFilter()),
                        child: const Text('Reset filters'),
                      ),
                  ],
                ),
                if (levels.isNotEmpty)
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('Closeness', style: theme.textTheme.labelLarge),
                      for (final c in levels)
                        FilterChip(
                          key: ValueKey('people-filter-closeness-${c.id}'),
                          avatar: ClosenessDot(index: c.colorIndex, size: 14),
                          label: Text(c.name),
                          selected: f.closenessIds.contains(c.id),
                          onSelected: (on) => setFilter(
                            filter(
                              closenessIds: toggled(f.closenessIds, c.id, on),
                            ),
                          ),
                        ),
                    ],
                  ),
                if (freqs.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('Contact every', style: theme.textTheme.labelLarge),
                      for (final q in freqs)
                        FilterChip(
                          key: ValueKey('people-filter-frequency-${q.id}'),
                          label: Text(frequencyLabel(q.n, q.unit)),
                          selected: f.frequencyIds.contains(q.id),
                          onSelected: (on) => setFilter(
                            filter(
                              frequencyIds: toggled(f.frequencyIds, q.id, on),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilterChip(
                      key: const ValueKey('people-filter-overdue'),
                      label: const Text('Overdue only'),
                      selected: f.overdueOnly,
                      onSelected: (on) => setFilter(filter(overdueOnly: on)),
                    ),
                    Text(
                      'Birthday scheduled',
                      style: theme.textTheme.labelLarge,
                    ),
                    SegmentedButton<int>(
                      key: const ValueKey('people-filter-birthday'),
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: 0, label: Text('Any')),
                        ButtonSegment(value: 1, label: Text('Yes')),
                        ButtonSegment(value: 2, label: Text('No')),
                      ],
                      selected: {
                        f.birthdayScheduled == null
                            ? 0
                            : (f.birthdayScheduled! ? 1 : 2),
                      },
                      onSelectionChanged: (s) => setFilter(
                        filter(
                          birthdayScheduled: switch (s.first) {
                            1 => true,
                            2 => false,
                            _ => null,
                          },
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    OutlinedButton.icon(
                      key: const ValueKey('people-edit-closeness'),
                      icon: const Icon(Icons.favorite_border, size: 18),
                      label: const Text('Closeness levels…'),
                      onPressed: () => ClosenessLevelsDialog.show(context),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('people-edit-frequencies'),
                      icon: const Icon(Icons.update, size: 18),
                      label: const Text('Contact every…'),
                      onPressed: () => FrequenciesDialog.show(context),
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
}

const Object _keep = Object();

// ---- rows ------------------------------------------------------------------

typedef _RowAction = Future<void> Function(PersonRow);

String _day(DateTime? utc) => utc == null ? '—' : formatDate(wallFromUtc(utc));

String _dayMonth(DateTime utc) {
  final w = wallFromUtc(utc);
  return '${twoDigits(w.day)}-${twoDigits(w.month)}';
}

class _Icons extends StatelessWidget {
  const _Icons({
    required this.row,
    required this.onSchedule,
    required this.onStart,
    required this.onEnd,
    required this.onBirthday,
  });

  final PersonRow row;
  final _RowAction onSchedule, onStart, onEnd, onBirthday;

  @override
  Widget build(BuildContext context) {
    Widget btn(String key, IconData icon, String tip, _RowAction run) =>
        IconButton(
          key: ValueKey('$key-${row.id}'),
          tooltip: tip,
          visualDensity: VisualDensity.compact,
          iconSize: 20,
          icon: Icon(icon),
          onPressed: () => run(row),
        );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        btn(
          'person-schedule',
          Icons.event_available_outlined,
          'Schedule interaction',
          onSchedule,
        ),
        btn('person-start', Icons.play_arrow_outlined, 'Start interaction', onStart),
        btn('person-end', Icons.check_circle_outline, 'End interaction', onEnd),
        if (row.hasBirthday)
          btn(
            'person-birthday',
            Icons.cake_outlined,
            'Schedule birthday',
            onBirthday,
          ),
      ],
    );
  }
}

class _ClosenessChip extends StatelessWidget {
  const _ClosenessChip(this.level);

  final PersonCloseness? level;

  @override
  Widget build(BuildContext context) {
    final l = level;
    if (l == null) return const Text('—');
    final dark = Theme.of(context).brightness == Brightness.dark;
    final c = closenessColors(l.colorIndex, dark: dark);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: urgencyOutline(c.bg, dark: dark)),
      ),
      child: Text(
        l.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: c.fg, fontSize: 12.5),
      ),
    );
  }
}

Widget _birthdayCell(
  BuildContext context,
  PersonRow r,
  Person? person, {
  required bool wide,
}) {
  final b = r.nextBirthday;
  if (b == null) return const Text('—');
  final age = ageOn(person?.birthYear, b);
  final d = r.daysToBirthday ?? 0;
  final scheduled = r.birthdayScheduled;
  final scheme = Theme.of(context).colorScheme;
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: Text(
          '${_dayMonth(b)} · ${d == 0 ? 'today' : 'in $d d'}'
          '${age == null ? '' : ' · $age'}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      const SizedBox(width: 4),
      Tooltip(
        message: scheduled ? 'Birthday scheduled' : 'Birthday not scheduled',
        child: Icon(
          scheduled ? Icons.check_circle : Icons.cancel_outlined,
          key: ValueKey(
            'person-birthday-${scheduled ? 'scheduled' : 'unscheduled'}-${r.id}',
          ),
          size: 18,
          color: scheduled ? Colors.green : scheme.error,
        ),
      ),
    ],
  );
}

Widget _daysToNext(BuildContext context, PersonRow r) {
  final d = r.daysToNext;
  if (d == null) return const Text('—');
  return Text(
    '$d',
    key: ValueKey('person-days-to-next-${r.id}'),
    style: d < 0 ? TextStyle(color: Theme.of(context).colorScheme.error) : null,
  );
}

Widget _interactionsCell(PersonRow r) => Text(
  r.interactionCount == 0
      ? '0'
      : '${r.interactionCount} · ${r.newestInteraction ?? ''}',
  maxLines: 1,
  overflow: TextOverflow.ellipsis,
);

Widget _nameButton(BuildContext context, WidgetRef ref, PersonRow r) =>
    InkWell(
      key: ValueKey('person-name-${r.id}'),
      onTap: () => openPersonById(context, ref, r.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(
          r.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleSmall,
        ),
      ),
    );

const _wideWidths = [110.0, 90.0, 100.0, 70.0, 80.0, 170.0, 190.0];
const _wideLabels = [
  'Closeness',
  'Contact every',
  'Last contact',
  'Days since',
  'Days to next',
  'Birthday',
  'Interactions',
];

class _HeaderRow extends StatelessWidget {
  const _HeaderRow();

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelMedium;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
      child: Row(
        key: const ValueKey('people-header'),
        children: [
          Expanded(child: Text('Name', style: style)),
          for (var i = 0; i < _wideWidths.length; i++)
            SizedBox(
              width: _wideWidths[i],
              child: Text(_wideLabels[i], style: style),
            ),
        ],
      ),
    );
  }
}

class _WideRow extends ConsumerWidget {
  const _WideRow({
    required this.row,
    required this.person,
    required this.closeness,
    required this.frequency,
    required this.onSchedule,
    required this.onStart,
    required this.onEnd,
    required this.onBirthday,
  });

  final PersonRow row;
  final Person? person;
  final PersonCloseness? closeness;
  final PersonFrequency? frequency;
  final _RowAction onSchedule, onStart, onEnd, onBirthday;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget cell(int i, Widget child) => SizedBox(
      width: _wideWidths[i],
      child: Align(alignment: Alignment.centerLeft, child: child),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      child: GlassSurface(
        radius: 14,
        shadow: false,
        blurWindow: false,
        child: Padding(
          key: ValueKey('person-row-${row.id}'),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Row(
            children: [
              PersonIcon(name: row.name, icon: person?.icon, size: 28),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  children: [
                    Flexible(child: _nameButton(context, ref, row)),
                    const SizedBox(width: 4),
                    _Icons(
                      row: row,
                      onSchedule: onSchedule,
                      onStart: onStart,
                      onEnd: onEnd,
                      onBirthday: onBirthday,
                    ),
                  ],
                ),
              ),
              cell(0, _ClosenessChip(closeness)),
              cell(
                1,
                Text(
                  frequency == null
                      ? '—'
                      : frequencyLabel(frequency!.n, frequency!.unit),
                ),
              ),
              cell(2, Text(_day(row.lastContact))),
              cell(3, Text(row.daysSince == null ? '—' : '${row.daysSince}')),
              cell(4, _daysToNext(context, row)),
              cell(5, _birthdayCell(context, row, person, wide: true)),
              cell(6, _interactionsCell(row)),
            ],
          ),
        ),
      ),
    );
  }
}

class _PhoneRow extends ConsumerWidget {
  const _PhoneRow({
    required this.row,
    required this.person,
    required this.closeness,
    required this.frequency,
    required this.onSchedule,
    required this.onStart,
    required this.onEnd,
    required this.onBirthday,
  });

  final PersonRow row;
  final Person? person;
  final PersonCloseness? closeness;
  final PersonFrequency? frequency;
  final _RowAction onSchedule, onStart, onEnd, onBirthday;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final small = Theme.of(context).textTheme.bodySmall;
    Widget line(String label, Widget value) => Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 104, child: Text(label, style: small)),
          Expanded(child: Align(alignment: Alignment.centerLeft, child: value)),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: GlassSurface(
        radius: 14,
        shadow: false,
        blurWindow: false,
        child: Padding(
          key: ValueKey('person-row-${row.id}'),
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  PersonIcon(name: row.name, icon: person?.icon, size: 32),
                  const SizedBox(width: 10),
                  Expanded(child: _nameButton(context, ref, row)),
                  _ClosenessChip(closeness),
                ],
              ),
              _Icons(
                row: row,
                onSchedule: onSchedule,
                onStart: onStart,
                onEnd: onEnd,
                onBirthday: onBirthday,
              ),
              line(
                'Contact every',
                Text(
                  frequency == null
                      ? '—'
                      : frequencyLabel(frequency!.n, frequency!.unit),
                ),
              ),
              line('Last contact', Text(_day(row.lastContact))),
              line(
                'Days since',
                Text(row.daysSince == null ? '—' : '${row.daysSince}'),
              ),
              line('Days to next', _daysToNext(context, row)),
              if (row.hasBirthday)
                line(
                  'Birthday',
                  _birthdayCell(context, row, person, wide: false),
                ),
              line('Interactions', _interactionsCell(row)),
            ],
          ),
        ),
      ),
    );
  }
}
