import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;

import '../data/database.dart';
import '../domain/people_rules.dart';
import '../domain/people_service.dart';
import '../domain/person_mentions.dart';
import 'providers.dart';

/// The People section's service (people, closeness levels, "Contact every"
/// choices, interactions derived from `+Name` in action names).
final peopleServiceProvider = Provider<PeopleService>(
  (ref) => PeopleService(
    ref.watch(databaseProvider),
    ref.watch(actionServiceProvider),
  ),
);

/// Every person, sorted by name (emoji ignored).
final peopleProvider = StreamProvider<List<Person>>(
  (ref) => ref.watch(peopleServiceProvider).watchPeople(),
);

/// The names `+Name` links are matched against in every action view.
final peopleRefsProvider = Provider<List<PersonRef>>((ref) {
  final people = ref.watch(peopleProvider).value ?? const <Person>[];
  return [for (final p in people) PersonRef(p.id, p.name)];
});

/// The computed rows of the People views (last contact, next contact, ...).
final peopleRowsProvider = StreamProvider<List<PersonRow>>(
  (ref) => ref.watch(peopleServiceProvider).watchRows(),
);

/// Closeness levels in their own order.
final peopleClosenessProvider = StreamProvider<List<PersonCloseness>>(
  (ref) => ref.watch(peopleServiceProvider).watchCloseness(),
);

/// "Contact every" choices in their own order.
final peopleFrequenciesProvider = StreamProvider<List<PersonFrequency>>(
  (ref) => ref.watch(peopleServiceProvider).watchFrequencies(),
);

/// The two views of the People section.
enum PeopleTab {
  keep('Keep in touch'),
  all('All');

  const PeopleTab(this.label);
  final String label;
}

/// Sort and filters of one People view (the search text lives in the screen).
class PeopleViewState {
  const PeopleViewState({
    this.sort = PeopleSort.name,
    this.ascending = true,
    this.filter = const PeopleFilter(),
  });

  final PeopleSort sort;
  final bool ascending;

  /// Its `search` is ignored here (the screen adds it).
  final PeopleFilter filter;

  bool get filterActive =>
      filter.closenessIds.isNotEmpty ||
      filter.frequencyIds.isNotEmpty ||
      filter.overdueOnly ||
      filter.birthdayScheduled != null;

  bool get isDefault => sort == PeopleSort.name && ascending && !filterActive;

  PeopleViewState copyWith({
    PeopleSort? sort,
    bool? ascending,
    PeopleFilter? filter,
  }) => PeopleViewState(
    sort: sort ?? this.sort,
    ascending: ascending ?? this.ascending,
    filter: filter ?? this.filter,
  );
}

final peopleViewProvider = StateProvider.family<PeopleViewState, PeopleTab>(
  (ref, tab) => const PeopleViewState(),
);

/// The synced People settings (names and numbers), defaults filled in.
final peopleSettingsProvider = StreamProvider<Map<String, String>>(
  (ref) => ref.watch(peopleServiceProvider).settings.watchAll(),
);

/// "2 weeks", "1 month".
String frequencyLabel(int n, String unit) {
  final one = unit.endsWith('s') ? unit.substring(0, unit.length - 1) : unit;
  return '$n ${n == 1 ? one : unit}';
}
