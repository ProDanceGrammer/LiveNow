import '../core/ids.dart';
import 'database.dart';

/// Tables holding starter rows (see [seedPeopleLists]).
const List<String> kPeopleSeededTables = [
  'people_closeness',
  'people_frequencies',
];

/// Fixed stamp of the starter rows. Every device derives the SAME ids and the
/// same text, so the rows are identical everywhere. They are inserted before
/// the sync triggers exist (onCreate/onUpgrade run before `beforeOpen`), so
/// they are not logged as local edits; `beforeOpen` then gives them a version
/// with the shared `seed` stamp derived from this old `updated_at`
/// (`backfillSeedVersions`): any real edit wins over it and two devices' seed
/// copies are never a conflict. (Letting the generic reconcile stamp them
/// would give each device its own stamp and a conflict on the first sync.)
const String kPeopleSeedStamp = '2026-01-01T00:00:00.000000Z';

String closenessSeedId(int index) => deriveId('people-seed', 'closeness', index);
String frequencySeedId(int index) => deriveId('people-seed', 'frequency', index);

const _closeness = [('Family', 5), ('Best friend', 4), ('Friend', 2), ('Acquaintance', 0)];
const _frequencies = [
  (1, 'weeks'),
  (2, 'weeks'),
  (1, 'months'),
  (3, 'months'),
  (6, 'months'),
  (1, 'years'),
];

/// Inserts the starter closeness levels and "Contact every" choices (ignored
/// when a row with that id exists).
Future<void> seedPeopleLists(AppDatabase db) async {
  for (var i = 0; i < _closeness.length; i++) {
    await db.customStatement(
      'INSERT OR IGNORE INTO people_closeness '
      '(id, name, color_index, position, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [closenessSeedId(i), _closeness[i].$1, _closeness[i].$2, i, kPeopleSeedStamp, kPeopleSeedStamp],
    );
  }
  for (var i = 0; i < _frequencies.length; i++) {
    await db.customStatement(
      'INSERT OR IGNORE INTO people_frequencies '
      '(id, n, unit, position, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)',
      [frequencySeedId(i), _frequencies[i].$1, _frequencies[i].$2, i, kPeopleSeedStamp, kPeopleSeedStamp],
    );
  }
}
