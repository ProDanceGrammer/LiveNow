import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// Schema 19 -> 20: `actions.notifications` (TEXT, null = none) and
/// `actions.notifications_off` (BOOL, default false).
void main() {
  test('a v19 database gets the two notification columns with defaults', () async {
    final dir = await Directory.systemTemp.createTemp('livenow_v20_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/db.sqlite');

    // A current database holding one action ...
    var db = AppDatabase.forTesting(NativeDatabase(file));
    await db.customStatement(
      "INSERT INTO actions (id, name, created_at, updated_at) "
      "VALUES ('a1', 'Old action', 't', 't')",
    );
    await db.close();

    // ... turned back into what v19 looked like: no such columns.
    final raw = sqlite.sqlite3.open(file.path);
    final triggers = raw.select(
      "SELECT name FROM sqlite_master WHERE type = 'trigger' "
      "AND tbl_name = 'actions'",
    );
    for (final t in triggers) {
      raw.execute('DROP TRIGGER "${t['name']}"');
    }
    raw.execute('ALTER TABLE actions DROP COLUMN notifications');
    raw.execute('ALTER TABLE actions DROP COLUMN notifications_off');
    raw.execute('PRAGMA user_version = 19');
    raw.close();

    db = AppDatabase.forTesting(NativeDatabase(file));
    addTearDown(db.close);
    final a = await db.select(db.actionsTable).getSingle();
    expect(a.name, 'Old action');
    expect(a.notifications, isNull);
    expect(a.notificationsOff, isFalse);

    // The new columns work and are tracked by the sync triggers.
    await db.customStatement(
      "UPDATE actions SET notifications = '[{\"n\":1,\"u\":\"hours\"}]', "
      "notifications_off = 1 WHERE id = 'a1'",
    );
    final b = await db.select(db.actionsTable).getSingle();
    expect(b.notifications, '[{"n":1,"u":"hours"}]');
    expect(b.notificationsOff, isTrue);
    final cols = await db.customSelect('PRAGMA table_info(actions)').get();
    expect(
      cols.map((r) => r.read<String>('name')),
      containsAll(['notifications', 'notifications_off']),
    );
  });
}
