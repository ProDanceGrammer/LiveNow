import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/data/queries.dart';
import 'package:livenow/data/reminders/reminder_scheduler.dart';
import 'package:livenow/domain/action_service.dart';
import 'package:livenow/domain/notification_rules.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/domain/reminder_plan.dart';

const _hourJson = '[{"n":1,"u":"hours"}]';

class _Sink implements ReminderSink {
  List<ReminderMoment> last = const [];
  @override
  Future<void> replaceAll(List<ReminderMoment> moments) async => last = moments;
}

void main() {
  setUpAll(initPostponeTimeZoneData);

  late AppDatabase db;
  late ActionService service;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    service = ActionService(db);
  });
  tearDown(() => db.close());

  Future<ActionRow> row(String id) =>
      (db.select(db.actionsTable)..where((t) => t.id.equals(id))).getSingle();

  Future<String> template(Map<String, Object?> payload) async {
    await db
        .into(db.actionTemplatesTable)
        .insert(
          ActionTemplatesTableCompanion.insert(
            id: 'tpl',
            name: 'Dentist visit',
            payload: jsonEncode({'name': 'Dentist visit', ...payload}),
          ),
        );
    return 'tpl';
  }

  test('createAction / updateAction store notifications and mute', () async {
    final id = await service.createAction(
      name: 'Walk',
      notifications: _hourJson,
      notificationsOff: true,
    );
    var r = await row(id);
    expect((r.notifications, r.notificationsOff), (_hourJson, true));

    // Absent = unchanged for callers that do not know about them.
    await service.updateAction(
      actionId: id,
      name: 'Walk 2',
      postponeFlex: 'flexible',
      isAllDay: false,
    );
    r = await row(id);
    expect((r.notifications, r.notificationsOff), (_hourJson, true));
  });

  test('the template payload round trip: draft and created action', () async {
    final tpl = await template({
      'notifications': _hourJson,
      'notificationsOff': true,
    });
    final start = DateTime.utc(2030, 5, 6, 8);
    final draft = await service.templateDraft(tpl, startUtc: start);
    expect(draft.notifications, _hourJson);
    expect(draft.notificationsOff, isTrue);

    final id = await service.createFromTemplateAt(tpl, start);
    final r = await row(id);
    expect((r.notifications, r.notificationsOff), (_hourJson, true));
    final plain = await service.createFromTemplate(tpl);
    expect((await row(plain)).notifications, _hourJson);
    final now = await service.createFromTemplateStarted(tpl);
    expect((await row(now)).notifications, _hourJson);
  });

  test('a template without them gives none', () async {
    final tpl = await template({});
    final id = await service.createFromTemplate(tpl);
    final r = await row(id);
    expect((r.notifications, r.notificationsOff), (null, false));
  });

  test('Continue copies them to the new action', () async {
    final id = await service.createAction(
      name: 'Read',
      startAt: DateTime.now().toUtc().subtract(const Duration(minutes: 30)),
      endAt: DateTime.now().toUtc().add(const Duration(minutes: 30)),
      notifications: _hourJson,
      notificationsOff: true,
    );
    final newId = (await service.continueSameAction(id)).newActionId;
    final r = await row(newId);
    expect((r.notifications, r.notificationsOff), (_hourJson, true));
  });

  test('watchUpcoming also returns far actions with notifications and '
      'all-day ones, but not muted ones', () async {
    final q = ViewQueries(db);
    final base = DateTime.now().toUtc();
    // 45 plain upcoming actions fill the 40 limit ...
    for (var i = 0; i < 45; i++) {
      await service.createAction(
        name: 'plain $i',
        startAt: base.add(Duration(hours: 1 + i)),
        endAt: base.add(Duration(hours: 2 + i)),
      );
    }
    // ... a far action with a long lead is still delivered, and so is an
    // all-day one; a muted one is left out of the extra query.
    final far = await service.createAction(
      name: 'far',
      startAt: base.add(const Duration(days: 60)),
      endAt: base.add(const Duration(days: 60, hours: 1)),
      notifications: '[{"n":1,"u":"months"}]',
    );
    final allDay = await service.createAction(
      name: 'all-day',
      startAt: base.add(const Duration(days: 30)),
      isAllDay: true,
      notifications: _hourJson,
    );
    final muted = await service.createAction(
      name: 'muted',
      startAt: base.add(const Duration(days: 61)),
      endAt: base.add(const Duration(days: 61, hours: 1)),
      notifications: _hourJson,
      notificationsOff: true,
    );
    final items = await q.watchUpcoming().first;
    final ids = items.map((i) => i.id).toSet();
    expect(ids, containsAll([far, allDay]));
    expect(ids, isNot(contains(muted)));
    expect(items.length, 40 + 2);
    final farItem = items.firstWhere((i) => i.id == far);
    expect(farItem.notifications, '[{"n":1,"u":"months"}]');
    expect(farItem.notificationsOff, isFalse);
  });

  test('the scheduler turns an action row into lead moments and honours '
      'the mute', () async {
    final now = DateTime.utc(2026, 10, 11, 12);
    final source = StreamController<List<ActionListItem>>();
    final sink = _Sink();
    final scheduler = ReminderScheduler(
      source: source.stream,
      sink: sink,
      clock: () => now,
      settle: Duration.zero,
    )..start();
    addTearDown(() async {
      scheduler.dispose();
      await source.close();
    });
    ActionListItem item(String id, {bool off = false}) => ActionListItem(
      id: id,
      name: id,
      done: false,
      startAt: now.add(const Duration(hours: 3)),
      endAt: now.add(const Duration(hours: 4)),
      isAllDay: false,
      notifications: _hourJson,
      notificationsOff: off,
    );
    source.add([item('a'), item('b', off: true)]);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      [for (final m in sink.last) (m.actionId, m.kind)],
      [
        ('a', ReminderKind.lead),
        ('a', ReminderKind.start),
        ('a', ReminderKind.end),
      ],
    );
    expect(
      decodeNotifications(_hourJson).single,
      const NotificationEntry(1, NotificationUnit.hours),
    );
  });
}
