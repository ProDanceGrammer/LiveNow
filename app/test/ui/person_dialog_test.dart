import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/action_service.dart';
import 'package:livenow/ui/account_icon_codec.dart';
import 'package:livenow/ui/dialog_stack.dart';
import 'package:livenow/ui/providers.dart';
import 'package:livenow/ui/widgets/birthday_wheel_picker.dart' show kMonthNames;
import 'package:livenow/ui/widgets/person_dialog.dart';
import 'package:livenow/ui/widgets/person_icon.dart';

import 'people_test_support.dart';

void main() {
  setUpAll(initPeopleTestZone);

  late AppDatabase db;

  Widget opener(String? personId) => Builder(
    builder: (context) => Scaffold(
      body: Center(
        child: TextButton(
          key: const ValueKey('open'),
          onPressed: () async {
            Person? p;
            if (personId != null) {
              p = await (db.select(
                db.peopleTable,
              )..where((t) => t.id.equals(personId))).getSingle();
            }
            if (context.mounted) PersonDialog.show(context, existing: p);
          },
          child: const Text('open'),
        ),
      ),
    ),
  );

  Future<void> open(WidgetTester tester, {String? personId}) async {
    desktopView(tester);
    await mount(tester, db, opener(personId));
    await tester.tap(find.byKey(const ValueKey('open')));
    await settle(tester);
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 6));
    resetStackedDialogsForTest();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Future<List<Person>> people(WidgetTester tester) async =>
      (await tester.runAsync(() => db.select(db.peopleTable).get()))!;

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.tap(find.byKey(ValueKey(key)));
    await settle(tester);
  }

  setUp(() {
    db = newPeopleDb();
  });
  tearDown(() => db.close());

  testWidgets('creates a person; the calendar and "No year" set the birthday', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('Not set'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('person-name')), 'Anna');
    await tapKey(tester, 'person-closeness-${famId()}');
    await tapKey(tester, 'person-frequency-${weekId()}');
    final now = DateTime.now();
    await tapKey(tester, 'person-birthday-field');
    await tester.pumpAndSettle();
    await tester.tap(find.text('15'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    final month = kMonthNames[now.month - 1];
    expect(find.text('15 $month ${now.year}'), findsOneWidget);
    await tapKey(tester, 'person-birthday-no-year');
    expect(find.text('15 $month'), findsOneWidget);
    await tapKey(tester, 'person-save');
    final list = await people(tester);
    expect(list, hasLength(1));
    final p = list.single;
    expect(p.name, 'Anna');
    expect(p.closenessId, famId());
    expect(p.frequencyId, weekId());
    expect([p.birthDay, p.birthMonth, p.birthYear], [15, now.month, null]);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('person-dialog')), findsNothing);
    await unmount(tester);
  });

  testWidgets('a stored year shows; No year drops it; Clear removes it', (
    tester,
  ) async {
    late String id;
    await tester.runAsync(
      () async => id = await peopleServiceOf(db).createPerson(
        name: 'Mom',
        birthDay: 9,
        birthMonth: 12,
        birthYear: 1990,
      ),
    );
    await open(tester, personId: id);
    expect(find.text('9 December 1990'), findsOneWidget);
    await tapKey(tester, 'person-birthday-no-year');
    expect(find.text('9 December'), findsOneWidget);
    await tapKey(tester, 'person-save');
    var p = (await people(tester)).single;
    expect([p.birthDay, p.birthMonth, p.birthYear], [9, 12, null]);
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.byKey(const ValueKey('open')));
    await settle(tester);
    expect(find.text('9 December'), findsOneWidget);
    await tapKey(tester, 'person-birthday-clear');
    expect(find.text('Not set'), findsOneWidget);
    await tapKey(tester, 'person-save');
    p = (await people(tester)).single;
    expect([p.birthDay, p.birthMonth, p.birthYear], [null, null, null]);
    await unmount(tester);
  });

  testWidgets('phone: Day / Month / Year wheels pick the birthday', (
    tester,
  ) async {
    // The default 800x600 surface is the phone layout.
    late String id;
    await tester.runAsync(
      () async => id = await peopleServiceOf(db).createPerson(
        name: 'Mom',
        birthDay: 31,
        birthMonth: 1,
        birthYear: 1991,
      ),
    );
    await mount(tester, db, opener(id));
    await tester.tap(find.byKey(const ValueKey('open')));
    await settle(tester);
    expect(find.text('31 January 1991'), findsOneWidget);
    // No "No year" checkbox on the phone: the Year wheel has "—".
    expect(find.byKey(const ValueKey('person-birthday-no-year')), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('person-birthday-field')));
    await tester.tap(find.byKey(const ValueKey('person-birthday-field')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('birthday-wheel-dialog')), findsOneWidget);

    // One month up: February 1991 has 28 days, so day 31 snaps back to 28.
    await tester.drag(
      find.byKey(const ValueKey('birthday-wheel-month')),
      const Offset(0, -36),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('birthday-wheel-ok')));
    await tester.pumpAndSettle();
    expect(find.text('28 February 1991'), findsOneWidget);

    // The Year wheel's top entry is "—" (no year).
    await tapKey(tester, 'person-birthday-field');
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    for (var i = 0; i < 8; i++) {
      await tester.drag(
        find.byKey(const ValueKey('birthday-wheel-year')),
        const Offset(0, 36 * 13),
      );
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(const ValueKey('birthday-wheel-ok')));
    await tester.pumpAndSettle();
    expect(find.text('28 February'), findsOneWidget);
    await tapKey(tester, 'person-save');
    final p = (await people(tester)).single;
    expect([p.birthDay, p.birthMonth, p.birthYear], [28, 2, null]);
    await unmount(tester);
  });

  testWidgets('a taken name is refused', (tester) async {
    final s = peopleServiceOf(db);
    await tester.runAsync(() => s.createPerson(name: 'Anna'));
    await open(tester);
    await tester.enterText(find.byKey(const ValueKey('person-name')), 'anna');
    await tapKey(tester, 'person-save');
    expect(find.textContaining('already a person'), findsOneWidget);
    expect(await people(tester), hasLength(1));
    await unmount(tester);
  });

  testWidgets('a new person cannot add interactions yet', (tester) async {
    await open(tester);
    final btn = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('person-interaction-new')),
    );
    expect(btn.onPressed, isNull);
    final link = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('person-interaction-link')),
    );
    expect(link.onPressed, isNull);
    await unmount(tester);
  });

  testWidgets('New... opens the action editor with "Meet +Name" typed in', (
    tester,
  ) async {
    late String id;
    await tester.runAsync(
      () async => id = await peopleServiceOf(db).createPerson(name: 'Mom'),
    );
    await open(tester, personId: id);
    await tapKey(tester, 'person-interaction-new');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('action-editor-dialog')), findsOneWidget);
    expect(find.text('Meet +Mom'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('Link existing action appends +Name, refreshes, Undo reverts', (
    tester,
  ) async {
    late String id, a, b;
    await tester.runAsync(() async {
      id = await peopleServiceOf(db).createPerson(name: 'Mom');
      final actions = ActionService(db);
      a = await actions.createAction(name: 'Buy flowers');
      b = await actions.createAction(name: 'Old +Mom');
    });
    await open(tester, personId: id);
    expect(find.byKey(ValueKey('person-interaction-$a')), findsNothing);
    await tapKey(tester, 'person-interaction-link');
    await tester.pumpAndSettle();
    // The person's own interactions are not offered.
    expect(find.text('Old +Mom'), findsOneWidget); // only in the dialog list
    await tester.tap(find.text('Buy flowers'));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 300));

    Future<String> nameOf(String actionId) async => (await tester.runAsync(
      () => (db.select(db.actionsTable)..where((t) => t.id.equals(actionId)))
          .map((r) => r.name)
          .getSingle(),
    ))!;
    expect(await nameOf(a), 'Buy flowers +Mom');
    expect(find.byKey(ValueKey('person-interaction-$a')), findsOneWidget);
    expect(await nameOf(b), 'Old +Mom');

    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(await nameOf(a), 'Buy flowers');
    expect(find.byKey(ValueKey('person-interaction-$a')), findsNothing);
    await unmount(tester);
  });

  testWidgets('a rename renames +Name in actions and offers Undo', (
    tester,
  ) async {
    final s = peopleServiceOf(db);
    late String id;
    await tester.runAsync(() async {
      id = await s.createPerson(name: 'Mom');
      await ActionService(db).createAction(name: 'Call +Mom today');
    });
    await open(tester, personId: id);
    await tester.enterText(find.byKey(const ValueKey('person-name')), 'Mother');
    await tapKey(tester, 'person-save');

    Future<String> actionName() async => (await tester.runAsync(
      () async => (await db.select(db.actionsTable).get()).single.name,
    ))!;
    expect(await actionName(), 'Call +Mother today');
    expect((await people(tester)).single.name, 'Mother');

    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(await actionName(), 'Call +Mom today');
    expect((await people(tester)).single.name, 'Mom');
    await unmount(tester);
  });

  testWidgets('emoji icon is stored; a picture replaces it', (tester) async {
    final s = peopleServiceOf(db);
    late String id;
    await tester.runAsync(() async => id = await s.createPerson(name: 'Mom'));
    // A real 4x4 PNG so encodeAccountIcon can decode it.
    final png = await tester.runAsync<Uint8List>(() async {
      final rec = ui.PictureRecorder();
      ui.Canvas(rec).drawRect(
        const ui.Rect.fromLTWH(0, 0, 4, 4),
        ui.Paint()..color = const Color(0xFFFF0000),
      );
      final img = await rec.endRecording().toImage(4, 4);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List();
    });
    desktopView(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          accountIconPickerProvider.overrideWithValue(() async => png),
        ],
        child: MaterialApp(home: opener(id)),
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('open')));
    await settle(tester);

    await tester.enterText(find.byKey(const ValueKey('person-emoji')), 'X');
    await tapKey(tester, 'person-save');
    expect((await people(tester)).single.icon, 'X');

    await tester.tap(find.byKey(const ValueKey('open')));
    await settle(tester);
    await tapKey(tester, 'person-picture-pick');
    await tapKey(tester, 'person-save');
    final icon = (await people(tester)).single.icon!;
    expect(icon.startsWith(kPersonPicturePrefix), isTrue);
    expect(
      () => base64Decode(icon.substring(kPersonPicturePrefix.length)),
      returnsNormally,
    );
    await unmount(tester);
  });

  testWidgets('delete asks first, then removes the person (Undo restores)', (
    tester,
  ) async {
    final s = peopleServiceOf(db);
    late String id;
    await tester.runAsync(() async => id = await s.createPerson(name: 'Mom'));
    await open(tester, personId: id);
    await tapKey(tester, 'person-delete');
    expect(await people(tester), hasLength(1));
    await tapKey(tester, 'person-delete-confirm');
    expect(await people(tester), isEmpty);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('person-dialog')), findsNothing);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(await people(tester), hasLength(1));
    await unmount(tester);
  });

  testWidgets('lists interactions, newest first', (tester) async {
    final s = peopleServiceOf(db);
    late String id, a1, a2;
    await tester.runAsync(() async {
      id = await s.createPerson(name: 'Mom');
      final actions = ActionService(db);
      a1 = await actions.createAction(
        name: 'Old +Mom',
        startAt: DateTime.utc(2026, 1, 1, 10),
        endAt: DateTime.utc(2026, 1, 1, 11),
      );
      a2 = await actions.createAction(
        name: 'New +Mom',
        startAt: DateTime.utc(2026, 3, 1, 10),
        endAt: DateTime.utc(2026, 3, 1, 11),
      );
    });
    await open(tester, personId: id);
    final y1 = tester
        .getTopLeft(find.byKey(ValueKey('person-interaction-$a1')))
        .dy;
    final y2 = tester
        .getTopLeft(find.byKey(ValueKey('person-interaction-$a2')))
        .dy;
    expect(y2 < y1, isTrue);
    await unmount(tester);
  });
}
