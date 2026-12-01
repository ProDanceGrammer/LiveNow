import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/data/people_seed.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// Schema 20 -> 21: people, people_closeness, people_frequencies,
/// app_settings, with the starter lists seeded once.
void main() {
  test('a fresh database has the starter lists', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final c = await db.select(db.peopleClosenessTable).get();
    final f = await db.select(db.peopleFrequenciesTable).get();
    expect(c, hasLength(4));
    expect(f, hasLength(6));
    expect(c.map((r) => r.id), contains(closenessSeedId(3)));
    expect(f.map((r) => r.id), contains(frequencySeedId(5)));
  });

  test('a v20 database gets the tables and the seed, once', () async {
    final dir = await Directory.systemTemp.createTemp('livenow_v21_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/db.sqlite');

    var db = AppDatabase.forTesting(NativeDatabase(file));
    await db.customStatement(
      "INSERT INTO actions (id, name, created_at, updated_at) "
      "VALUES ('a1', 'Old action', 't', 't')",
    );
    await db.close();

    // Turn it back into what v20 looked like: no People tables.
    final raw = sqlite.sqlite3.open(file.path);
    for (final t in [
      'people',
      'people_closeness',
      'people_frequencies',
      'app_settings',
    ]) {
      raw.execute('DROP TABLE $t');
    }
    raw.execute("DELETE FROM sync_versions WHERE tbl IN "
        "('people','people_closeness','people_frequencies','app_settings')");
    raw.execute('PRAGMA user_version = 20');
    raw.close();

    db = AppDatabase.forTesting(NativeDatabase(file));
    expect((await db.select(db.actionsTable).getSingle()).name, 'Old action');
    expect(await db.select(db.peopleClosenessTable).get(), hasLength(4));
    final f = await db.select(db.peopleFrequenciesTable).get();
    expect(f, hasLength(6));
    expect(f.map((r) => r.id), contains(frequencySeedId(0)));

    // The seed rows are versioned for sync (by reconcileSyncVersions).
    final v = await db
        .customSelect(
          "SELECT COUNT(*) AS n FROM sync_versions "
          "WHERE tbl IN ('people_closeness', 'people_frequencies')",
        )
        .getSingle();
    expect(v.read<int>('n'), 10);

    // A deleted starter row stays deleted after the next open.
    await db.customStatement(
      'DELETE FROM people_closeness WHERE id = ?',
      [closenessSeedId(0)],
    );
    await db.close();
    db = AppDatabase.forTesting(
      NativeDatabase(
        file,
        setup: (raw) => raw.execute('PRAGMA foreign_keys = ON;'),
      ),
    );
    addTearDown(db.close);
    expect(await db.select(db.peopleClosenessTable).get(), hasLength(3));

    // The new tables work, with the person FK set to NULL on a delete.
    await db.customStatement(
      "INSERT INTO people (id, name, closeness_id, created_at, updated_at) "
      "VALUES ('p1', 'Mom', '${closenessSeedId(1)}', 't', 't')",
    );
    await db.customStatement(
      'DELETE FROM people_closeness WHERE id = ?',
      [closenessSeedId(1)],
    );
    final p = await db.select(db.peopleTable).getSingle();
    expect(p.closenessId, isNull);
  });
}
