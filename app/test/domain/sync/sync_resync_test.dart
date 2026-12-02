import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/domain/action_service.dart';
import 'package:livenow/domain/sync/sync_models.dart';

import 'sync_harness.dart';

const _ts = '2026-01-01T00:00:00.000000Z';

/// The peer as an OLD build sees it: the changes of [dropTable] are skipped
/// (an unknown table) while the cursor still moves past them.
class _OldBuildTransport extends InProcessTransport {
  _OldBuildTransport(super.server, super.clientId, this.dropTable);

  final String dropTable;

  @override
  Future<SyncPullPage> pull(int sinceSeq, {int limit = 500}) async {
    final page = await super.pull(sinceSeq, limit: limit);
    return SyncPullPage(
      [
        for (final c in page.changes)
          if (c.table != dropTable) c,
      ],
      nextSeq: page.nextSeq,
      done: page.done,
    );
  }
}

void main() {
  late SyncDevice hub;
  late SyncDevice phone;

  setUp(() async {
    hub = SyncDevice();
    phone = SyncDevice();
    await hub.id;
    await phone.id;
  });

  tearDown(() async {
    await hub.close();
    await phone.close();
  });

  test('resyncEverything brings rows a skipped table lost, once', () async {
    for (var i = 0; i < 3; i++) {
      await hub.exec(
        "INSERT INTO people (id, name, created_at, updated_at) "
        "VALUES ('p$i', 'Person $i', '$_ts', '$_ts')",
      );
    }
    await ActionService(hub.db).createAction(name: 'Plain action');
    await ActionService(phone.db).createAction(name: 'Phone action');

    // The old build syncs: it misses the people but moves its cursor.
    await phone.engine.sync(
      _OldBuildTransport(hub, await phone.id, 'people'),
    );
    expect(await phone.count('people'), 0);
    expect(await phone.count('actions'), 2);

    // A normal sync after the update still does not bring them.
    await syncWith(phone, hub);
    expect(await phone.count('people'), 0);

    final conflictsBefore = await phone.count('sync_conflicts');
    final hubConflictsBefore = await hub.count('sync_conflicts');
    final report = await phone.engine.resyncEverything(
      InProcessTransport(hub, await phone.id),
    );
    expect(report.pulled, greaterThanOrEqualTo(3));
    expect(await phone.count('people'), 3);
    // No duplicates anywhere.
    expect(await phone.count('actions'), 2);
    expect(await hub.count('actions'), 2);
    expect(await hub.count('people'), 3);
    // Rows that were already in sync raised no new conflicts.
    expect(await phone.count('sync_conflicts'), conflictsBefore);
    expect(await hub.count('sync_conflicts'), hubConflictsBefore);
    expect(await phone.dump(), equals(await hub.dump()));

    // A second run changes nothing.
    await phone.engine.resyncEverything(
      InProcessTransport(hub, await phone.id),
    );
    expect(await phone.count('people'), 3);
    expect(await phone.count('actions'), 2);
    expect(await phone.dump(), equals(await hub.dump()));
  });
}
