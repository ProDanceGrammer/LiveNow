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

  testWidgets('creates a person with closeness, frequency and birthday', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(find.byKey(const ValueKey('person-name')), 'Anna');
    await tapKey(tester, 'person-closeness-${famId()}');
    await tapKey(tester, 'person-frequency-${weekId()}');
    await tester.enterText(find.byKey(const ValueKey('person-birth-day')), '9');
    await tester.enterText(
      find.byKey(const ValueKey('person-birth-month')),
      '12',
    );
    await tester.enterText(
      find.byKey(const ValueKey('person-birth-year')),
      '1990',
    );
    await tapKey(tester, 'person-save');
    final list = await people(tester);
    expect(list, hasLength(1));
    final p = list.single;
    expect(p.name, 'Anna');
    expect(p.closenessId, famId());
    expect(p.frequencyId, weekId());
    expect([p.birthDay, p.birthMonth, p.birthYear], [9, 12, 1990]);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('person-dialog')), findsNothing);
    await unmount(tester);
  });

  testWidgets('validates the birthday and a taken name', (tester) async {
    final s = peopleServiceOf(db);
    await tester.runAsync(() => s.createPerson(name: 'Anna'));
    await open(tester);
    await tester.enterText(find.byKey(const ValueKey('person-name')), 'anna');
    await tester.enterText(
      find.byKey(const ValueKey('person-birth-day')),
      '31',
    );
    await tester.enterText(
      find.byKey(const ValueKey('person-birth-month')),
      '2',
    );
    await tapKey(tester, 'person-save');
    expect(find.byKey(const ValueKey('person-birthday-error')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('person-birth-day')), '');
    await tester.enterText(
      find.byKey(const ValueKey('person-birth-month')),
      '',
    );
    await tapKey(tester, 'person-save');
    expect(find.textContaining('already a person'), findsOneWidget);
    expect(await people(tester), hasLength(1));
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
