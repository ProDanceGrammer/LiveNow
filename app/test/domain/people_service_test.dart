import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/core/settings.dart';
import 'package:livenow/core/time_codec.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/data/people_seed.dart';
import 'package:livenow/domain/action_service.dart';
import 'package:livenow/domain/app_settings_service.dart';
import 'package:livenow/domain/people_service.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:timezone/timezone.dart' as tz;

void main() {
  setUpAll(() {
    initPostponeTimeZoneData();
    AppSettings.setTimeZoneName('Europe/Istanbul');
  });

  late AppDatabase db;
  late ActionService actions;
  late PeopleService people;

  setUp(() {
    db = AppDatabase.forTesting(
      NativeDatabase.memory(
        setup: (raw) => raw.execute('PRAGMA foreign_keys = ON;'),
      ),
    );
    actions = ActionService(db);
    people = PeopleService(db, actions);
  });
  tearDown(() => db.close());

  initPostponeTimeZoneData();
  AppSettings.setTimeZoneName('Europe/Istanbul');
  final loc = tz.getLocation('Europe/Istanbul');
  DateTime local(int y, int m, int d, [int h = 0]) =>
      DateTime.fromMillisecondsSinceEpoch(
        tz.TZDateTime(loc, y, m, d, h).millisecondsSinceEpoch,
        isUtc: true,
      );
  // Tue 10 Nov 2026, 12:00 local.
  final now = local(2026, 11, 10, 12);

  Future<dynamic> action(String id) async => (await (db.select(
    db.actionsTable,
  )..where((t) => t.id.equals(id))).getSingleOrNull());

  test('starter lists are seeded on a fresh database', () async {
    final c = await people.watchCloseness().first;
    expect([for (final x in c) x.name], [
      'Family',
      'Best friend',
      'Friend',
      'Acquaintance',
    ]);
    expect([for (final x in c) x.colorIndex], [5, 4, 2, 0]);
    expect(c.first.id, closenessSeedId(0));
    final f = await people.watchFrequencies().first;
    expect([for (final x in f) '${x.n} ${x.unit}'], [
      '1 weeks',
      '2 weeks',
      '1 months',
      '3 months',
      '6 months',
      '1 years',
    ]);
  });

  group('people CRUD', () {
    test('name is cleaned and unique ignoring case', () async {
      final id = await people.createPerson(name: '  Mom ');
      expect((await people.person(id))!.name, 'Mom');
      expect(
        () => people.createPerson(name: 'mOM'),
        throwsA(isA<PersonNameTakenException>()),
      );
      final other = await people.createPerson(name: 'Dad');
      expect(
        () => people.renamePerson(other, 'MOM'),
        throwsA(isA<PersonNameTakenException>()),
      );
    });

    test('birthday is validated', () async {
      expect(
        () => people.createPerson(name: 'A', birthDay: 31, birthMonth: 2),
        throwsA(isA<ArgumentError>()),
      );
      final id = await people.createPerson(
        name: 'Leap',
        birthDay: 29,
        birthMonth: 2,
      );
      expect((await people.person(id))!.birthDay, 29);
    });

    test('update keeps absent fields; delete + undo restores the row', () async {
      final id = await people.createPerson(name: 'Mom', icon: 'x', note: 'n');
      await people.updatePerson(id, note: const Value('changed'));
      final p = (await people.person(id))!;
      expect(p.note, 'changed');
      expect(p.icon, 'x');
      final undo = await people.deletePerson(id);
      expect(await people.person(id), isNull);
      await people.undoDeletePerson(undo!);
      expect((await people.person(id))!.note, 'changed');
    });

    test('watchPeople sorts by name ignoring emoji', () async {
      await people.createPerson(name: 'Zed');
      await people.createPerson(name: '\u{1F642} Anna');
      await people.createPerson(name: 'Bob');
      expect([for (final p in await people.watchPeople().first) p.name], [
        '\u{1F642} Anna',
        'Bob',
        'Zed',
      ]);
    });
  });

  group('rename', () {
    test('renames mentions in actions in one go and undo reverts both', () async {
      final mom = await people.createPerson(name: 'Mom');
      await people.createPerson(name: 'Mom Jr');
      final a1 = await actions.createAction(name: 'Meet +Mom');
      final a2 = await actions.createAction(name: 'Call +mom and +Mom Jr');
      final a3 = await actions.createAction(name: 'Mom is nice');
      final undo = await people.renamePerson(mom, 'Mum');
      expect((await people.person(mom))!.name, 'Mum');
      expect((await action(a1)).name, 'Meet +Mum');
      expect((await action(a2)).name, 'Call +Mum and +Mom Jr');
      expect((await action(a3)).name, 'Mom is nice');
      await people.undoRename(undo!);
      expect((await people.person(mom))!.name, 'Mom');
      expect((await action(a1)).name, 'Meet +Mom');
      expect((await action(a2)).name, 'Call +mom and +Mom Jr');
    });

    test('interactions stream follows a rename', () async {
      final mom = await people.createPerson(name: 'Mom');
      await actions.createAction(name: 'Meet +Mom');
      expect((await people.watchInteractions().first)[mom], hasLength(1));
      await people.renamePerson(mom, 'Mum');
      expect((await people.watchInteractions().first)[mom], hasLength(1));
    });
  });

  group('closeness and frequencies', () {
    test('create appends; move rewrites positions', () async {
      final a = await people.createCloseness('Colleague', colorIndex: 9);
      var rows = await people.watchCloseness().first;
      expect(rows.last.id, a);
      expect(rows.last.position, 4);
      expect(rows.last.colorIndex, 6, reason: 'clamped to 0..6');
      await people.moveCloseness(a, up: true);
      rows = await people.watchCloseness().first;
      expect(rows[3].id, a);
      expect([for (final r in rows) r.position], [0, 1, 2, 3, 4]);
      await people.moveCloseness(rows.first.id, up: true); // no-op
      expect((await people.watchCloseness().first).first.id, rows.first.id);
    });

    test('frequency validation and move', () async {
      expect(() => people.createFrequency(0, 'days'), throwsArgumentError);
      expect(() => people.createFrequency(1, 'hours'), throwsArgumentError);
      final id = await people.createFrequency(10, 'days');
      await people.moveFrequency(id, up: true);
      final rows = await people.watchFrequencies().first;
      expect(rows[rows.length - 2].id, id);
    });

    test('delete closeness sets people to null and undo restores', () async {
      final c = closenessSeedId(0);
      final p = await people.createPerson(name: 'Mom', closenessId: c);
      final q = await people.createPerson(name: 'Dad');
      final undo = await people.deleteCloseness(c);
      expect((await people.person(p))!.closenessId, isNull);
      expect((await people.watchCloseness().first).length, 3);
      await people.undoDeleteCloseness(undo!);
      expect((await people.person(p))!.closenessId, c);
      expect((await people.person(q))!.closenessId, isNull);
      expect((await people.watchCloseness().first).first.id, c);
    });

    test('delete frequency sets people to null and undo restores', () async {
      final f = frequencySeedId(1);
      final p = await people.createPerson(name: 'Mom', frequencyId: f);
      final undo = await people.deleteFrequency(f);
      expect((await people.person(p))!.frequencyId, isNull);
      await people.undoDeleteFrequency(undo!);
      expect((await people.person(p))!.frequencyId, f);
    });
  });

  group('schedule interaction', () {
    test('no contact yet: today + 2 days, all-day Meet +Name', () async {
      final p = await people.createPerson(name: 'Mom');
      final id = await people.scheduleInteraction(p, now);
      final a = await action(id);
      expect(a.name, 'Meet +Mom');
      expect(a.isAllDay, isTrue);
      expect(dateTimeFromDb(a.startAt), local(2026, 11, 12));
    });

    test('goes on last contact + frequency; overdue falls to today + N', () async {
      final p = await people.createPerson(
        name: 'Mom',
        frequencyId: frequencySeedId(0), // 1 week
      );
      await actions.createAction(
        name: 'Lunch +Mom',
        startAt: local(2026, 11, 8, 13),
        endAt: local(2026, 11, 8, 14),
      );
      var id = await people.scheduleInteraction(p, now);
      expect(dateTimeFromDb((await action(id)).startAt), local(2026, 11, 15));

      await people.settings.set(AppSettingKeys.overdueDays, '4');
      await db.customStatement("UPDATE actions SET start_at = ?, end_at = ?", [
        dateTimeToDb(local(2026, 9, 1, 13)),
        dateTimeToDb(local(2026, 9, 1, 14)),
      ]);
      id = await people.scheduleInteraction(p, now);
      expect(dateTimeFromDb((await action(id)).startAt), local(2026, 11, 14));
    });

    test('the meet prefix comes from settings', () async {
      final p = await people.createPerson(name: 'Mom');
      await people.settings.set(AppSettingKeys.meetPrefix, 'Visit ');
      final id = await people.scheduleInteraction(p, now);
      expect((await action(id)).name, 'Visit +Mom');
    });
  });

  group('start / end interaction', () {
    test('start: timed from now for 60 min, open occurrence', () async {
      final p = await people.createPerson(name: 'Mom');
      final id = await people.startInteraction(p, now);
      final a = await action(id);
      expect(dateTimeFromDb(a.startAt), now);
      expect(dateTimeFromDb(a.endAt), now.add(const Duration(minutes: 60)));
      expect(a.done, isFalse);
      final occ = await db.select(db.actionOccurrencesTable).get();
      expect(occ.single.actionId, id);
      expect(occ.single.finishedAt, isNull);
    });

    test('end: finished, ends now, length = average of past meetings', () async {
      final p = await people.createPerson(name: 'Mom');
      await actions.createAction(
        name: 'Tea +Mom',
        startAt: local(2026, 11, 1, 10),
        endAt: local(2026, 11, 1, 12),
      );
      final id = await people.endInteraction(p, now);
      final a = await action(id);
      expect(dateTimeFromDb(a.endAt), now);
      expect(dateTimeFromDb(a.startAt), now.subtract(const Duration(hours: 2)));
      expect(a.done, isTrue);
      expect(a.completedAt, dateTimeToDb(now));
      final occ = await db.select(db.actionOccurrencesTable).get();
      expect(occ.single.outcome, 'done');
      expect(occ.single.finishedAt, isNotNull);
    });
  });

  group('birthday', () {
    test('schedules the next birthday and the gift; twice = no duplicates', () async {
      final p = await people.createPerson(
        name: 'Mom',
        birthDay: 5,
        birthMonth: 12,
      );
      final r = await people.scheduleBirthday(p, now);
      expect(r.giftId, isNotNull);
      final b = await action(r.birthdayId);
      expect(b.name, 'Birthday of +Mom');
      expect(b.isAllDay, isTrue);
      expect(dateTimeFromDb(b.startAt), local(2026, 12, 5));
      final g = await action(r.giftId!);
      expect(g.name, 'Buy a gift to birthday for Mom');
      expect(dateTimeFromDb(g.startAt), local(2026, 11, 21));

      final again = await people.scheduleBirthday(p, now);
      expect(again.birthdayId, r.birthdayId);
      expect(again.giftId, r.giftId);
      expect((await db.select(db.actionsTable).get()).length, 2);
    });

    test('the gift is the birthday\'s previous action, once', () async {
      final p = await people.createPerson(
        name: 'Mom',
        birthDay: 5,
        birthMonth: 12,
      );
      final r = await people.scheduleBirthday(p, now);
      await people.scheduleBirthday(p, now);
      final edges = await db.select(db.actionDependenciesTable).get();
      expect(edges, hasLength(1));
      expect(edges.single.predecessorId, r.giftId);
      expect(edges.single.successorId, r.birthdayId);
    });

    test('no gift (day past): no edge', () async {
      final p = await people.createPerson(
        name: 'Mom',
        birthDay: 20,
        birthMonth: 11,
      );
      await people.scheduleBirthday(p, now);
      expect(await db.select(db.actionDependenciesTable).get(), isEmpty);
    });

    test('only the birthday is an interaction of Mom, not the gift; Mom\'s interactions', () async {
      final p = await people.createPerson(
        name: 'Mom',
        birthDay: 5,
        birthMonth: 12,
      );
      final r = await people.scheduleBirthday(p, now);
      final ids = {for (final i in await people.interactionsOf(p)) i.actionId};
      expect(ids, {r.birthdayId});
      expect((await action(r.birthdayId)).name, contains('+Mom'));
    });

    test('a template without + still yields +Name', () async {
      await people.settings.set(AppSettingKeys.birthdayName, 'Cake for {Name}');
      final p = await people.createPerson(
        name: 'Mom',
        birthDay: 5,
        birthMonth: 12,
      );
      final r = await people.scheduleBirthday(p, now);
      expect((await action(r.birthdayId)).name, 'Cake for +Mom');
      expect((await people.rows(now)).single.birthdayScheduled, isTrue);
    });

    test('gift day already past: only the birthday', () async {
      final p = await people.createPerson(
        name: 'Mom',
        birthDay: 20,
        birthMonth: 11,
      );
      final r = await people.scheduleBirthday(p, now);
      expect(r.giftId, isNull);
      expect((await db.select(db.actionsTable).get()).length, 1);
    });

    test('a passed birthday goes to next year (29 Feb -> 28 Feb)', () async {
      final p = await people.createPerson(
        name: 'Leap',
        birthDay: 29,
        birthMonth: 2,
      );
      final r = await people.scheduleBirthday(p, now);
      expect(
        dateTimeFromDb((await action(r.birthdayId)).startAt),
        local(2027, 2, 28),
      );
    });

    test('no birthday throws', () async {
      final p = await people.createPerson(name: 'Mom');
      expect(
        () => people.scheduleBirthday(p, now),
        throwsA(isA<PersonBirthdayMissingException>()),
      );
    });

    test('rows: birthdayScheduled flips, by id or by name', () async {
      final p = await people.createPerson(
        name: 'Mom',
        birthDay: 5,
        birthMonth: 12,
      );
      var row = (await people.rows(now)).single;
      expect(row.hasBirthday, isTrue);
      expect(row.birthdayScheduled, isFalse);
      expect(row.daysToBirthday, 25);
      await people.scheduleBirthday(p, now);
      row = (await people.rows(now)).single;
      expect(row.birthdayScheduled, isTrue);

      // A hand-made action with the filled name also counts.
      final q = await people.createPerson(
        name: 'Dad',
        birthDay: 6,
        birthMonth: 12,
      );
      await actions.createAction(
        name: 'Birthday of Dad',
        startAt: local(2026, 12, 6),
        isAllDay: true,
      );
      final rows = {for (final r in await people.rows(now)) r.id: r};
      expect(rows[q]!.birthdayScheduled, isTrue);
    });
  });

  group('linkAction', () {
    test('appends +Name, is idempotent, and undo restores the name', () async {
      final p = await people.createPerson(name: 'Mom');
      final a = await actions.createAction(name: 'Call');
      final undo = await people.linkAction(a, p);
      expect(undo, isNotNull);
      expect((await action(a)).name, 'Call +Mom');
      expect((await people.interactionsOf(p)).map((i) => i.actionId), [a]);
      expect(await people.linkAction(a, p), isNull);
      expect((await action(a)).name, 'Call +Mom');
      await undo!();
      expect((await action(a)).name, 'Call');
      expect(await people.interactionsOf(p), isEmpty);
    });
  });

  test('rows: days to scheduled = days to the nearest future +Name', () async {
    await people.createPerson(name: 'Mom');
    var row = (await people.rows(now)).single;
    expect(row.daysToScheduled, isNull);
    await actions.createAction(
      name: 'Meet +Mom',
      startAt: local(2026, 11, 28),
      isAllDay: true,
    );
    await actions.createAction(
      name: 'Later +Mom',
      startAt: local(2026, 12, 20),
      isAllDay: true,
    );
    await actions.createAction(
      name: 'Past +Mom',
      startAt: local(2026, 11, 1),
      isAllDay: true,
    );
    row = (await people.rows(now)).single;
    expect(row.daysToScheduled, 18);
  });

  test('rows: last contact, next contact, overdue, counts', () async {
    final p = await people.createPerson(
      name: 'Mom',
      frequencyId: frequencySeedId(0),
      closenessId: closenessSeedId(0),
    );
    await actions.createAction(
      name: 'Tea +Mom',
      startAt: local(2026, 11, 1, 10),
      endAt: local(2026, 11, 1, 11),
    );
    var row = (await people.rows(now)).single;
    expect(row.id, p);
    expect(row.lastContact, local(2026, 11, 1, 10));
    expect(row.daysSince, 9);
    expect(row.nextContact, local(2026, 11, 8));
    expect(row.daysToNext, -2);
    expect(row.overdue, isTrue);
    expect(row.interactionCount, 1);

    await actions.createAction(
      name: 'Dinner +Mom',
      startAt: local(2026, 11, 14, 19),
      endAt: local(2026, 11, 14, 21),
    );
    row = (await people.rows(now)).single;
    expect(row.daysToNext, 4, reason: 'planned beats last + frequency');
    expect(row.newestInteraction, 'Dinner +Mom');
    expect(row.closenessPosition, 0);
  });
}
