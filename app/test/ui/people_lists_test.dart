import 'package:drift/drift.dart' as drift;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/ui/dialog_stack.dart';
import 'package:livenow/ui/widgets/people_lists_dialogs.dart';

import 'people_test_support.dart';

void main() {
  setUpAll(initPeopleTestZone);

  late AppDatabase db;
  setUp(() => db = newPeopleDb());
  tearDown(() => db.close());

  Future<void> open(WidgetTester tester, Widget dialogHost) async {
    desktopView(tester);
    await mount(tester, db, dialogHost);
    await tester.tap(find.byKey(const ValueKey('open')));
    await settle(tester);
  }

  Widget host(void Function(BuildContext) show) => Builder(
    builder: (context) => TextButton(
      key: const ValueKey('open'),
      onPressed: () => show(context),
      child: const Text('open'),
    ),
  );

  Future<void> unmount(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 6));
    resetStackedDialogsForTest();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Future<List<PersonCloseness>> levels(WidgetTester tester) async =>
      (await tester.runAsync(
        () => (db.select(
          db.peopleClosenessTable,
        )..orderBy([(t) => drift.OrderingTerm.asc(t.position)])).get(),
      ))!;

  Future<List<PersonFrequency>> freqs(WidgetTester tester) async =>
      (await tester.runAsync(
        () => (db.select(
          db.peopleFrequenciesTable,
        )..orderBy([(t) => drift.OrderingTerm.asc(t.position)])).get(),
      ))!;

  testWidgets('closeness editor: add, rename, colour, move, delete + undo', (
    tester,
  ) async {
    await open(tester, host(ClosenessLevelsDialog.show));
    expect((await levels(tester)).map((l) => l.name).toList(), [
      'Family',
      'Best friend',
      'Friend',
      'Acquaintance',
    ]);

    await tester.enterText(
      find.byKey(const ValueKey('closeness-new-name')),
      'Colleague',
    );
    await tester.tap(find.byKey(const ValueKey('closeness-add')));
    await settle(tester);
    var l = await levels(tester);
    expect(l.last.name, 'Colleague');
    final newId = l.last.id;

    await tester.enterText(
      find.byKey(ValueKey('closeness-name-$newId')),
      'Coworker',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect((await levels(tester)).last.name, 'Coworker');

    // Colour 6 = indigo.
    await tester.tap(find.byKey(ValueKey('closeness-color-$newId')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('closeness-color-$newId-6')));
    await tester.pumpAndSettle();
    await settle(tester);
    expect((await levels(tester)).last.colorIndex, 6);

    await tester.tap(find.byKey(ValueKey('closeness-up-$newId')));
    await settle(tester);
    l = await levels(tester);
    expect(l[3].id, newId);

    await tester.tap(find.byKey(ValueKey('closeness-delete-$newId')));
    await settle(tester);
    expect((await levels(tester)).any((x) => x.id == newId), isFalse);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect((await levels(tester)).any((x) => x.id == newId), isTrue);
    await unmount(tester);
  });

  testWidgets('frequency editor: add, edit n/unit, move, delete + undo', (
    tester,
  ) async {
    await open(tester, host(FrequenciesDialog.show));
    final first = (await freqs(tester)).first;
    expect('${first.n} ${first.unit}', '1 weeks');

    await tester.enterText(find.byKey(const ValueKey('freq-new-n')), '5');
    await tester.tap(find.byKey(const ValueKey('freq-add')));
    await settle(tester);
    var r = await freqs(tester);
    expect('${r.last.n} ${r.last.unit}', '5 weeks');
    final id = r.last.id;

    await tester.enterText(find.byKey(ValueKey('freq-n-$id')), '7');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect((await freqs(tester)).last.n, 7);

    await tester.tap(find.byKey(ValueKey('freq-unit-$id')));
    await settle(tester);
    await tester.tap(find.text('months').last);
    await settle(tester);
    expect((await freqs(tester)).last.unit, 'months');

    await tester.tap(find.byKey(ValueKey('freq-up-$id')));
    await settle(tester);
    r = await freqs(tester);
    expect(r[r.length - 2].id, id);

    await tester.tap(find.byKey(ValueKey('freq-delete-$id')));
    await settle(tester);
    expect((await freqs(tester)).any((x) => x.id == id), isFalse);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect((await freqs(tester)).any((x) => x.id == id), isTrue);
    await unmount(tester);
  });
}
