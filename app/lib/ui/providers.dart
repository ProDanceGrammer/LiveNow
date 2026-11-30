import 'package:drift/drift.dart' show OrderingTerm, Variable, innerJoin;
import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;

import '../core/stream_utils.dart' show debounced;
import '../core/time_codec.dart' show dateTimeFromDb, dateTimeToDb;
import '../data/database.dart';
import '../data/queries.dart';
import '../domain/action_service.dart';
import 'work_hours.dart';
import '../domain/action_urgency.dart';
import '../domain/bulk_edit_service.dart';
import '../domain/all_actions_view_rules.dart';
import '../domain/dependency_service.dart';
import '../domain/growth_rules.dart';
import '../domain/metric_service.dart';
import '../domain/name_sort.dart';
import '../domain/sequence_naming.dart' show normalizeForMatch;
import 'views/calendar_layout.dart';

final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

/// Bulk edits of several actions at once (directions, previous/next links).
final bulkEditServiceProvider = Provider<BulkEditService>(
  (ref) => BulkEditService(ref.watch(databaseProvider)),
);

final actionServiceProvider = Provider<ActionService>(
  (ref) => ActionService(
    ref.watch(databaseProvider),
    // Read at the moment of a postpone, so a change in Settings applies at once.
    workHours: () => ref.read(workHoursProvider),
  ),
);

final dependencyServiceProvider = Provider<DependencyService>(
  (ref) => DependencyService(ref.watch(databaseProvider)),
);

final viewQueriesProvider = Provider<ViewQueries>(
  (ref) => ViewQueries(ref.watch(databaseProvider)),
);

/// Page size of a Current Actions column and how much "Show more" adds.
const kCurrentPageSize = 100;

/// How many cards the right ("Not Done Yet") column loads.
final currentNotDoneLimitProvider = StateProvider<int>(
  (ref) => kCurrentPageSize,
);

/// How many cards the left ("Done Before") column loads.
final currentDoneLimitProvider = StateProvider<int>((ref) => kCurrentPageSize);

/// The one instant the Current Actions board uses as "now": it is passed to
/// the SQL column queries AND to every card, so a card's colour/done state
/// always agrees with the column it sits in. Refreshed once a minute; the
/// queries re-run with it and `distinctList` drops unchanged results.
final currentBoardNowProvider = Provider.autoDispose<DateTime>((ref) {
  ref.watch(minuteTickProvider);
  return DateTime.now().toUtc();
});

/// The Current board's search text (the name filter; '' = no search).
final currentSearchProvider = StateProvider<String>((ref) => '');

/// The ids matching the search, or null while there is none. Only watched
/// while a search is active, so it costs nothing otherwise.
final currentSearchIdsProvider = StreamProvider.autoDispose<Set<String>?>((
  ref,
) {
  final q = ref.watch(currentSearchProvider).trim().toLowerCase();
  if (q.isEmpty) return Stream.value(null);
  return ref.watch(viewQueriesProvider).watchNameMatchIds(q);
});

/// Runs [build] with the search's id filter; while the ids are still loading
/// the board keeps its previous rows (an empty stream stays "loading").
Stream<T> _withSearch<T>(Ref ref, Stream<T> Function(Set<String>? ids) build) {
  final ids = ref.watch(currentSearchIdsProvider);
  if (!ids.hasValue) return const Stream.empty();
  return build(ids.value);
}

final currentNotDoneProvider = StreamProvider.autoDispose<List<ActionListItem>>(
  (ref) => _withSearch(
    ref,
    (ids) => ref
        .watch(viewQueriesProvider)
        .watchCurrentNotDone(
          limit: ref.watch(currentNotDoneLimitProvider),
          nowUtc: ref.watch(currentBoardNowProvider),
          onlyIds: ids,
        ),
  ),
);

final currentDoneProvider = StreamProvider.autoDispose<List<ActionListItem>>(
  (ref) => _withSearch(
    ref,
    (ids) => ref
        .watch(viewQueriesProvider)
        .watchCurrentDone(
          limit: ref.watch(currentDoneLimitProvider),
          nowUtc: ref.watch(currentBoardNowProvider),
          onlyIds: ids,
        ),
  ),
);

/// Total not-done actions (the column header shows this, not the page size).
final currentNotDoneCountProvider = StreamProvider.autoDispose<int>(
  (ref) => _withSearch(
    ref,
    (ids) => ref
        .watch(viewQueriesProvider)
        .watchCurrentNotDoneCount(
          nowUtc: ref.watch(currentBoardNowProvider),
          onlyIds: ids,
        ),
  ),
);

/// Total done actions.
final currentDoneCountProvider = StreamProvider.autoDispose<int>(
  (ref) => _withSearch(
    ref,
    (ids) => ref
        .watch(viewQueriesProvider)
        .watchCurrentDoneCount(
          nowUtc: ref.watch(currentBoardNowProvider),
          onlyIds: ids,
        ),
  ),
);

/// How many day columns the calendar shows (1..7; a phone offers 1..3).
final calendarDayCountProvider = StateProvider<int>((ref) => 7);

/// The UTC instant of Istanbul midnight that starts the viewed range.
final calendarRangeStartProvider = StateProvider<DateTime>(
  (ref) => calendarAnchorStart(DateTime.now().toUtc(), 7),
);

/// Actions overlapping `[start, start + N days)`.
final calendarRangeProvider = StreamProvider.autoDispose<List<ActionListItem>>((
  ref,
) {
  final start = ref.watch(calendarRangeStartProvider);
  final days = ref.watch(calendarDayCountProvider);
  return ref
      .watch(viewQueriesProvider)
      .watchCalendarWeek(
        weekStartUtc: start,
        weekEndUtc: calendarAddDays(start, days),
      );
});

/// Changes the day count and re-anchors: 7 -> Monday of the current week,
/// 1..6 -> today.
void setCalendarDayCount(WidgetRef ref, int days) {
  ref.read(calendarDayCountProvider.notifier).state = days.clamp(1, 7);
  ref.read(calendarRangeStartProvider.notifier).state = calendarAnchorStart(
    DateTime.now().toUtc(),
    days.clamp(1, 7),
  );
}

/// Shifts the viewed range by [direction] * N days (-1 previous, +1 next).
void shiftCalendarRange(WidgetRef ref, int direction) {
  final days = ref.read(calendarDayCountProvider);
  final start = ref.read(calendarRangeStartProvider);
  ref.read(calendarRangeStartProvider.notifier).state = calendarAddDays(
    start,
    direction * days,
  );
}

/// Shifts the viewed range by [days] (negative = earlier) — the arrow keys
/// and Shift+scroll move one day at a time, unlike the header's page-sized
/// [shiftCalendarRange].
void shiftCalendarDays(WidgetRef ref, int days) {
  final start = ref.read(calendarRangeStartProvider);
  ref.read(calendarRangeStartProvider.notifier).state = calendarAddDays(
    start,
    days,
  );
}

/// How many hours of a day the calendar grid shows at once (its zoom); one
/// of [kCalendarZoomHours].
final calendarVisibleHoursProvider = StateProvider<int>(
  (ref) => kCalendarDefaultZoomHours,
);

/// Ctrl++ / Ctrl+- / Ctrl+scroll: [direction] > 0 zooms in (fewer hours
/// visible), < 0 zooms out.
void zoomCalendar(WidgetRef ref, int direction) {
  final notifier = ref.read(calendarVisibleHoursProvider.notifier);
  notifier.state = stepZoomHours(notifier.state, direction);
}

/// The calendar event last clicked (Delete removes it); null = none.
final calendarSelectedActionProvider = StateProvider<String?>((ref) => null);

/// Bumped by the "Today" button; the time grid scrolls the now-line to the
/// viewport centre when it changes.
final calendarScrollToNowProvider = StateProvider<int>((ref) => 0);

/// The "Today" button: re-anchors for the current day count and scrolls the
/// grid to the current time.
void goToCalendarToday(WidgetRef ref) {
  ref.read(calendarScrollToNowProvider.notifier).state++;
  ref.read(calendarRangeStartProvider.notifier).state = calendarAnchorStart(
    DateTime.now().toUtc(),
    ref.read(calendarDayCountProvider),
  );
}

/// All metrics, for the action editor's metric picker.
final metricsProvider = StreamProvider.autoDispose<List<Metric>>((ref) {
  final db = ref.watch(databaseProvider);
  return db.select(db.metricsTable).watch();
});

final metricServiceProvider = Provider<MetricService>(
  (ref) => MetricService(ref.watch(databaseProvider)),
);

/// The "depends on" edges between growth directions.
final metricDependenciesProvider =
    StreamProvider.autoDispose<List<MetricDependency>>((ref) {
      final db = ref.watch(databaseProvider);
      return db.select(db.metricDependenciesTable).watch();
    });

/// Actions linked to growth directions, as (metric id, action).
final metricLinkedActionsProvider =
    StreamProvider.autoDispose<List<(String, ActionRow)>>(
      (ref) => ref.watch(viewQueriesProvider).watchMetricLinkedActions(),
    );

/// Ticks once a minute so anything time-dependent (rolling windows, actions
/// becoming done as their end time passes) is recomputed.
final minuteTickProvider = StreamProvider.autoDispose<int>(
  (ref) => Stream.periodic(const Duration(minutes: 1), (i) => i),
);

/// Progress, weight and urgency of every growth direction, live.
final growthSnapshotProvider = Provider.autoDispose<AsyncValue<GrowthSnapshot>>(
  (ref) {
    ref.watch(minuteTickProvider);
    final metrics = ref.watch(metricsProvider);
    final dependencies = ref.watch(metricDependenciesProvider);
    final linked = ref.watch(metricLinkedActionsProvider);

    for (final v in [metrics, dependencies, linked]) {
      if (v.hasError) return AsyncValue.error(v.error!, v.stackTrace!);
    }
    if (!metrics.hasValue || !dependencies.hasValue || !linked.hasValue) {
      return const AsyncValue.loading();
    }

    final graph = GrowthGraph([
      for (final e in dependencies.requireValue)
        (metricId: e.metricId, dependsOnId: e.dependsOnId),
    ]);
    final growthMetrics = [
      for (final m in metrics.requireValue) GrowthMetric.fromRow(m),
    ];
    final stats = computeStats(
      metrics: growthMetrics,
      graph: graph,
      facts: [
        for (final (metricId, action) in linked.requireValue)
          LinkedActionFact.fromAction(metricId, action),
      ],
      nowUtc: DateTime.now().toUtc(),
    );
    return AsyncValue.data(
      GrowthSnapshot(metrics: growthMetrics, graph: graph, stats: stats),
    );
  },
);

/// A set of ids with value equality (a provider holding a plain Set would
/// notify its listeners on every recompute).
class IdSet {
  final Set<String> ids;
  const IdSet(this.ids);

  bool contains(String id) => ids.contains(id);

  @override
  bool operator ==(Object other) => other is IdSet && setEquals(ids, other.ids);

  @override
  int get hashCode => ids.length;
}

/// Growth directions that need data (white on the mindmap): no dated linked
/// action in their period or in the future, see `directionsNeedingData`. Null
/// while loading, so nothing flashes white. Recomputed every minute (the
/// window moves) and when links or directions change.
final emptyDirectionIdsProvider = Provider.autoDispose<IdSet?>((ref) {
  ref.watch(minuteTickProvider);
  final metrics = ref.watch(metricsProvider).value;
  final linked = ref.watch(metricLinkedActionsProvider).value;
  final dependencies = ref.watch(metricDependenciesProvider).value;
  if (metrics == null || linked == null || dependencies == null) return null;
  return IdSet(
    directionsNeedingData(
      // A direction that depends on others takes its progress from them.
      dependentIds: {for (final e in dependencies) e.metricId},
      metrics: [for (final m in metrics) GrowthMetric.fromRow(m)],
      links: [
        for (final (metricId, a) in linked) (metricId, dateTimeFromDb(a.startAt)),
      ],
      nowUtc: DateTime.now().toUtc(),
    ),
  );
});

/// "Urgency to Keep in Balance" per action id (sum of its directions'
/// urgencies), live. Actions with no linked direction are absent.
final actionUrgencyProvider = Provider.autoDispose<Map<String, double>>((ref) {
  final snapshot = ref.watch(growthSnapshotProvider).value;
  final linked = ref.watch(metricLinkedActionsProvider).value;
  if (snapshot == null || linked == null) return const {};
  return actionUrgencies([
    for (final (metricId, action) in linked) (metricId, action.id),
  ], snapshot.stats);
});

/// Whether the Templates tab is on screen (published by the screen: a hidden tab
/// stays alive but must not recompute anything).
final templatesTabVisibleProvider = StateProvider<bool>((ref) => false);

/// A tiny signature of the finished runs of the averages' 30-day window: it
/// changes only when a finished run is added, removed or edited, not on any other
/// write to `actions` (open actions, sync of unrelated rows). Debounced, so a burst
/// of writes (a sync merge) is one change.
final _finishedRunsSignatureProvider = StreamProvider.autoDispose<String>((ref) {
  final db = ref.watch(databaseProvider);
  final cutoff = dateTimeToDb(DateTime.now().toUtc().subtract(const Duration(days: 30)))!;
  return debounced<String>(
    db
        .customSelect(
          'SELECT COUNT(*) AS n, MAX(updated_at) AS m FROM actions '
          'WHERE done = 1 AND completed_at >= ? AND start_at IS NOT NULL '
          'AND end_at IS NOT NULL',
          variables: [Variable<String>(cutoff)],
          readsFrom: {db.actionsTable},
        )
        .watch()
        .map((rows) => '${rows.first.read<int>('n')}|${rows.first.read<String?>('m')}'),
    const Duration(seconds: 1),
  ).distinct();
});

/// Average real duration per template id (30-day mean of its runs, see
/// `ActionService.averagesByName`); templates without runs are absent.
///
/// ONE batched read for all templates. It is recomputed only when the template
/// names or the finished runs change, and only while the Templates tab is shown: a
/// hidden tab keeps its last value (and recomputes on show if something changed).
final templateAveragesProvider =
    AsyncNotifierProvider.autoDispose<TemplateAveragesNotifier, Map<String, Duration>>(
      TemplateAveragesNotifier.new,
    );

class TemplateAveragesNotifier extends AsyncNotifier<Map<String, Duration>> {
  Map<String, Duration>? _last;
  String? _computedFor;

  @override
  Future<Map<String, Duration>> build() async {
    final visible = ref.watch(templatesTabVisibleProvider);
    final templates = ref.watch(templatesProvider).value ?? const [];
    final signature = ref.watch(_finishedRunsSignatureProvider).value;
    final key = '${[for (final t in templates) t.name].join('')}|$signature';
    // Hidden: nothing is computed; the last values stay (empty before the first).
    if (!visible) return _last ?? const {};
    // Nothing changed since the last computation.
    if (key == _computedFor && _last != null) return _last!;
    final service = ref.read(actionServiceProvider);
    final byName = await service.averagesByName([for (final t in templates) t.name]);
    final out = <String, Duration>{
      for (final t in templates) t.id: ?byName[normalizeForMatch(t.name)],
    };
    _last = out;
    _computedFor = key;
    return out;
  }
}

/// All Countable Activities, for the action editor's activity picker.
final countableActivitiesProvider =
    StreamProvider.autoDispose<List<CountableActivity>>((ref) {
      final db = ref.watch(databaseProvider);
      return (db.select(
        db.countableActivitiesTable,
      )..orderBy([(t) => OrderingTerm.asc(t.name)])).watch().map(
        (rows) =>
            [...rows]..sort((a, b) => compareIgnoringEmoji(a.name, b.name)),
      );
    });

/// All saved "new from template" presets, by name ignoring leading emoji.
final templatesProvider = StreamProvider.autoDispose<List<ActionTemplate>>((
  ref,
) {
  final db = ref.watch(databaseProvider);
  return db
      .select(db.actionTemplatesTable)
      .watch()
      .map(
        (rows) =>
            [...rows]..sort((a, b) => compareIgnoringEmoji(a.name, b.name)),
      );
});

/// All not-done actions, for the action editor's predecessor/successor
/// picker.
/// The rows have `notes` / `resultNote` == null (not read).
final openActionsProvider = StreamProvider.autoDispose<List<ActionRow>>(
  (ref) => ref.watch(viewQueriesProvider).watchOpenActions(),
);

/// The actions that must happen before [actionId] (its current predecessors).
final predecessorsOfProvider = StreamProvider.autoDispose
    .family<List<ActionRow>, String>((ref, actionId) {
      final db = ref.watch(databaseProvider);
      final query = db.select(db.actionsTable).join([
        innerJoin(
          db.actionDependenciesTable,
          db.actionDependenciesTable.predecessorId.equalsExp(
            db.actionsTable.id,
          ),
        ),
      ])..where(db.actionDependenciesTable.successorId.equals(actionId));
      return query.watch().map(
        (rows) => rows.map((r) => r.readTable(db.actionsTable)).toList(),
      );
    });

/// The actions that must happen after [actionId] (its current successors).
final successorsOfProvider = StreamProvider.autoDispose
    .family<List<ActionRow>, String>((ref, actionId) {
      final db = ref.watch(databaseProvider);
      final query = db.select(db.actionsTable).join([
        innerJoin(
          db.actionDependenciesTable,
          db.actionDependenciesTable.successorId.equalsExp(db.actionsTable.id),
        ),
      ])..where(db.actionDependenciesTable.predecessorId.equals(actionId));
      return query.watch().map(
        (rows) => rows.map((r) => r.readTable(db.actionsTable)).toList(),
      );
    });

/// All actions regardless of status, most recently updated first — the
/// "see everything, including finished" view.
final allActionsProvider = StreamProvider.autoDispose<List<ActionListItem>>(
  (ref) => ref.watch(viewQueriesProvider).watchAllActions(),
);

/// The search text above the All list (matched case-insensitively against the
/// loaded names in Dart; empty = everything).
final allActionsQueryProvider = StateProvider.autoDispose<String>((ref) => '');

/// Which fields the All list's search text is matched against.
final allActionsSearchFlagsProvider = StateProvider.autoDispose<SearchFlags>(
  (ref) => const SearchFlags(),
);

/// The All list's waterfall sort (default: last edited first).
final allActionsSortProvider = StateProvider.autoDispose<List<SortKey>>(
  (ref) => kDefaultAllActionsSort,
);

/// The All list's filters.
final allActionsFiltersProvider = StateProvider.autoDispose<AllActionsFilters>(
  (ref) => const AllActionsFilters(),
);

// Lean link streams for the All list; only watched while a filter / search
// flag needs them (autoDispose drops them otherwise).
final allActionsMetricIdsProvider =
    StreamProvider.autoDispose<Map<String, Set<String>>>(
      (ref) => ref.watch(viewQueriesProvider).watchActionMetricIds(),
    );

/// Ids of the actions that have at least one growth direction; null while the
/// links load (so nothing flashes "unlinked"). Widgets `select` their own
/// `!contains(id)`, so only a block whose flag flips rebuilds.
final actionsWithDirectionsProvider = Provider.autoDispose<Set<String>?>((ref) {
  final links = ref.watch(allActionsMetricIdsProvider);
  final map = links.value;
  if (map == null) return null;
  return {
    for (final e in map.entries)
      if (e.value.isNotEmpty) e.key,
  };
});

/// metric id -> emoji, blank icons skipped. Value-equal on purpose: a mindmap
/// drag rewrites pos_x/pos_y (the metrics stream fires) but not the icons, so
/// nothing downstream recomputes.
class _IconMap {
  final Map<String, String> byId;
  const _IconMap(this.byId);

  @override
  bool operator ==(Object other) =>
      other is _IconMap && mapEquals(byId, other.byId);

  @override
  int get hashCode => byId.length;
}

final _iconByMetricIdProvider = Provider.autoDispose<_IconMap>((ref) {
  return ref.watch(
    metricsProvider.select((a) {
      final out = <String, String>{};
      for (final m in a.value ?? const <Metric>[]) {
        final icon = m.icon?.trim();
        if (icon != null && icon.isNotEmpty) out[m.id] = icon;
      }
      return _IconMap(out);
    }),
  );
});

/// The provider emits at most this many direction emojis, then '+n'; what
/// really shows is decided by the width of the place (calendar blocks) or a
/// count limit (cards, chips: 4).
const kMaxDirectionIcons = 12;

/// actionId -> the emojis of its linked growth directions joined by spaces
/// ('A B C D +2'); actions without any icon are absent. Widgets should
/// `.select((m) => m[id])` so only the affected block/card rebuilds.
final actionDirectionIconsProvider = Provider.autoDispose<Map<String, String>>((
  ref,
) {
  final links =
      ref.watch(allActionsMetricIdsProvider).value ??
      const <String, Set<String>>{};
  final icons = ref.watch(_iconByMetricIdProvider).byId;
  if (icons.isEmpty) return const {};
  final out = <String, String>{};
  links.forEach((actionId, metricIds) {
    // UUIDv7 ids sort by creation time: a stable order.
    final ids = metricIds.where(icons.containsKey).toList()..sort();
    if (ids.isEmpty) return;
    final shown = ids.take(kMaxDirectionIcons).map((id) => icons[id]!);
    final extra = ids.length - kMaxDirectionIcons;
    out[actionId] = [...shown, if (extra > 0) '+$extra'].join(' ');
  });
  return out;
});

class _NameMap {
  final Map<String, String> byId;
  const _NameMap(this.byId);

  @override
  bool operator ==(Object other) =>
      other is _NameMap && mapEquals(byId, other.byId);

  @override
  int get hashCode => byId.length;
}

/// metric id -> name of the directions that have an icon (value-equal, like
/// [_iconByMetricIdProvider]).
final _nameByIconMetricIdProvider = Provider.autoDispose<_NameMap>((ref) {
  return ref.watch(
    metricsProvider.select((a) {
      final out = <String, String>{};
      for (final m in a.value ?? const <Metric>[]) {
        final icon = m.icon?.trim();
        if (icon != null && icon.isNotEmpty) out[m.id] = m.name;
      }
      return _NameMap(out);
    }),
  );
});

/// actionId -> the direction names matching the chunks of
/// [actionDirectionIconsProvider]'s string: one name per shown emoji, plus a
/// last entry listing the hidden names (joined by ', ') when the '+n' chunk is
/// present. Same ordering and cap as the icons provider. Read with `ref.read`
/// on hover only.
final actionDirectionNamesProvider =
    Provider.autoDispose<Map<String, List<String>>>((ref) {
      final links =
          ref.watch(allActionsMetricIdsProvider).value ??
          const <String, Set<String>>{};
      final names = ref.watch(_nameByIconMetricIdProvider).byId;
      if (names.isEmpty) return const {};
      final out = <String, List<String>>{};
      links.forEach((actionId, metricIds) {
        final ids = metricIds.where(names.containsKey).toList()..sort();
        if (ids.isEmpty) return;
        out[actionId] = [
          for (final id in ids.take(kMaxDirectionIcons)) names[id]!,
          if (ids.length > kMaxDirectionIcons)
            ids.skip(kMaxDirectionIcons).map((id) => names[id]!).join(', '),
        ];
      });
      return out;
    });

final allActionsPredecessorsProvider =
    StreamProvider.autoDispose<Map<String, Set<String>>>(
      (ref) => ref.watch(viewQueriesProvider).watchPredecessorIds(),
    );
final allActionsSuccessorsProvider =
    StreamProvider.autoDispose<Map<String, Set<String>>>(
      (ref) => ref.watch(viewQueriesProvider).watchSuccessorIds(),
    );

/// Ids of actions whose notes contain the (lower-cased) query; watched only
/// while the Notes flag is on and the query is not empty.
final allActionsNotesMatchProvider = StreamProvider.autoDispose
    .family<Set<String>, String>(
      (ref, lowerQuery) =>
          ref.watch(viewQueriesProvider).watchNotesMatchIds(lowerQuery),
    );

/// The metric ids currently linked to [actionId].
final metricIdsOfProvider = StreamProvider.autoDispose
    .family<List<String>, String>((ref, actionId) {
      final db = ref.watch(databaseProvider);
      final query = db.select(db.actionMetricsTable)
        ..where((t) => t.actionId.equals(actionId));
      return query.watch().map((rows) => rows.map((r) => r.metricId).toList());
    });
