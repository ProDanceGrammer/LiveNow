import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/action_service.dart';
import 'package:livenow/ui/dialog_stack.dart';
import 'package:livenow/ui/screens/people_screen.dart';

import 'people_test_support.dart';

void main() {
  setUpAll(initPeopleTestZone);

  late AppDatabase db;
  late String mom, bob, cat;

  Future<void> seed(WidgetTester tester) async {
    db = newPeopleDb();
    addTearDown(db.close);
    await tester.runAsync(() async {
      final s = peopleServiceOf(db);
      mom = await s.createPerson(
        name: 'Mom',
        closenessId: famId(),
        frequencyId: weekId(),
        // 60 days ahead: the gift day (14 days before) is always still ahead.
        birthDay: DateTime.now().add(const Duration(days: 60)).day,
        birthMonth: DateTime.now().add(const Duration(days: 60)).month,
        birthYear: 1990,
      );
      bob = await s.createPerson(name: 'Bob', closenessId: friendId());
      cat = await s.createPerson(name: 'Cat', birthDay: 2, birthMonth: 3);
    });
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 6)); // toasts
    resetStackedDialogsForTest();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Finder name(String id) => find.byKey(ValueKey('person-name-$id'));

  testWidgets('Keep in touch shows only birthday+closeness, All everyone', (
    tester,
  ) async {
    desktopView(tester);
    await seed(tester);
    await mount(tester, db, const PeopleScreen());
    expect(name(mom), findsOneWidget);
    expect(name(bob), findsNothing);
    expect(name(cat), findsNothing);

    await tester.tap(find.byKey(const ValueKey('people-tab-all')));
    await settle(tester);
    expect(name(mom), findsOneWidget);
    expect(name(bob), findsOneWidget);
    expect(name(cat), findsOneWidget);
    // The birthday icon only exists for a person with a birthday.
    expect(find.byKey(ValueKey('person-birthday-$mom')), findsOneWidget);
    expect(find.byKey(ValueKey('person-birthday-$bob')), findsNothing);
    await unmount(tester);
  });

  testWidgets('sort chip flips the order and search filters', (tester) async {
    desktopView(tester);
    await seed(tester);
    await mount(tester, db, const PeopleScreen());
    await tester.tap(find.byKey(const ValueKey('people-tab-all')));
    await settle(tester);

    double top(String id) => tester.getTopLeft(name(id)).dy;
    expect(top(bob) < top(cat), isTrue);
    expect(top(cat) < top(mom), isTrue);

    await tester.tap(find.byKey(const ValueKey('people-options-all')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('people-sort-chip-name')));
    await settle(tester);
    expect(top(mom) < top(cat), isTrue);
    expect(top(cat) < top(bob), isTrue);

    await tester.enterText(
      find.byKey(const ValueKey('people-search-all')),
      'mo',
    );
    await settle(tester);
    expect(name(mom), findsOneWidget);
    expect(name(bob), findsNothing);
    await unmount(tester);
  });

  testWidgets('closeness filter chip narrows the list', (tester) async {
    desktopView(tester);
    await seed(tester);
    await mount(tester, db, const PeopleScreen());
    await tester.tap(find.byKey(const ValueKey('people-tab-all')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('people-options-all')));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('people-filter-closeness-${friendId()}')));
    await settle(tester);
    expect(name(bob), findsOneWidget);
    expect(name(mom), findsNothing);
    await unmount(tester);
  });

  testWidgets('schedule icon creates "Meet +Mom"; the toast Undo removes it', (
    tester,
  ) async {
    desktopView(tester);
    await seed(tester);
    await mount(tester, db, const PeopleScreen());
    await tester.tap(find.byKey(ValueKey('person-schedule-$mom')));
    await settle(tester);

    Future<List<ActionRow>> meets() => tester.runAsync(
      () => (db.select(db.actionsTable)
            ..where((t) => t.name.equals('Meet +Mom')))
          .get(),
    ).then((v) => v!);
    final created = await meets();
    expect(created, hasLength(1));
    expect(created.single.isAllDay, isTrue);
    expect(find.text('Undo'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(await meets(), isEmpty);
    await unmount(tester);
  });

  testWidgets('start and end icons create timed Meet actions', (tester) async {
    desktopView(tester);
    await seed(tester);
    await mount(tester, db, const PeopleScreen());
    await tester.tap(find.byKey(ValueKey('person-start-$mom')));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('person-end-$mom')));
    await settle(tester);
    final rows = (await tester.runAsync(
      () => (db.select(db.actionsTable)
            ..where((t) => t.name.equals('Meet +Mom')))
          .get(),
    ))!;
    expect(rows, hasLength(2));
    expect(rows.every((r) => !r.isAllDay && r.endAt != null), isTrue);
    expect(rows.where((r) => r.done), hasLength(1));
    await unmount(tester);
  });

  testWidgets('birthday icon schedules both, the toast lists both names', (
    tester,
  ) async {
    desktopView(tester);
    await seed(tester);
    await mount(tester, db, const PeopleScreen());
    await tester.tap(find.byKey(ValueKey('person-birthday-$mom')));
    await settle(tester);
    final all = (await tester.runAsync(
      () => db.select(db.actionsTable).get(),
    ))!;
    final names = all.map((r) => r.name).toSet();
    // Only the birthday carries +Mom; the gift is a plain name.
    expect(names, contains('Birthday of +Mom'));
    expect(names, contains('Buy a gift to birthday for Mom'));
    // The toast shows both names, one line each.
    final toast = find.byWidgetPredicate(
      (w) =>
          w is RichText &&
          w.text.toPlainText().contains('"Birthday of +Mom"') &&
          w.text.toPlainText().contains('"Buy a gift to birthday for Mom"') &&
          w.text.toPlainText().contains('\n'),
    );
    expect(toast, findsOneWidget);
    // The Birthday cell shows the age.
    expect(find.textContaining('y.o.'), findsWidgets);
    // The gift is the birthday's previous action.
    final edges = (await tester.runAsync(
      () => db.select(db.actionDependenciesTable).get(),
    ))!;
    expect(edges, hasLength(1));
    // One Undo deletes both.
    await tester.tap(find.text('Undo'));
    await settle(tester);
    final left = (await tester.runAsync(
      () => db.select(db.actionsTable).get(),
    ))!;
    expect(left, isEmpty);
    await unmount(tester);
  });

  testWidgets('scheduled birthday counts as an interaction; days to scheduled', (
    tester,
  ) async {
    desktopView(tester);
    await seed(tester);
    await mount(tester, db, const PeopleScreen());
    expect(
      tester.widget<Text>(find.byKey(ValueKey('person-days-to-scheduled-$mom'))).data,
      '—',
    );
    await tester.tap(find.byKey(ValueKey('person-schedule-$mom')));
    await settle(tester);
    // "Meet +Mom" is planned in the future now.
    final t = tester.widget<Text>(
      find.byKey(ValueKey('person-days-to-scheduled-$mom')),
    );
    expect(t.data, isNot('—'));
    expect(find.textContaining('Meet +Mom'), findsWidgets);
    await unmount(tester);
  });

  testWidgets('the whole row opens the person; the icons keep their tap', (
    tester,
  ) async {
    desktopView(tester);
    await seed(tester);
    await mount(tester, db, const PeopleScreen());
    await tester.tap(find.byKey(ValueKey('person-row-$mom')));
    await settle(tester);
    expect(find.byKey(const ValueKey('person-dialog')), findsOneWidget);
    resetStackedDialogsForTest();
    await unmount(tester);
  });

  testWidgets('sort levels: add, flip and remove', (tester) async {
    desktopView(tester);
    await seed(tester);
    await mount(tester, db, const PeopleScreen());
    await tester.tap(find.byKey(const ValueKey('people-tab-all')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('people-options-all')));
    await settle(tester);
    expect(find.byKey(const ValueKey('people-sort-chip-name')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('people-sort-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Days to scheduled').last);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('people-sort-chip-daysToScheduled')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('people-sort-chip-name')), findsOneWidget);
    // Remove the name level.
    final del = find.descendant(
      of: find.byKey(const ValueKey('people-sort-chip-name')),
      matching: find.byWidgetPredicate(
        (w) =>
            w is Icon &&
            (w.icon == Icons.cancel ||
                w.icon == Icons.clear ||
                w.icon == Icons.close),
      ),
    );
    await tester.tap(del);
    await settle(tester);
    expect(find.byKey(const ValueKey('people-sort-chip-name')), findsNothing);
    expect(
      find.byKey(const ValueKey('people-sort-chip-daysToScheduled')),
      findsOneWidget,
    );
    await unmount(tester);
  });

  testWidgets('measured columns: one-line closeness and date, short interactions', (
    tester,
  ) async {
    desktopView(tester);
    db = newPeopleDb();
    addTearDown(() => tester.runAsync(db.close));
    late String zed;
    const longName = 'Long conversation about everything +Zed';
    await tester.runAsync(() async {
      final s = peopleServiceOf(db);
      final level = await s.createCloseness('Best friend forever');
      zed = await s.createPerson(name: 'Zed', closenessId: level);
      final start = DateTime.now().toUtc().subtract(const Duration(days: 3));
      await ActionService(db).createAction(
        name: longName,
        startAt: start,
        endAt: start.add(const Duration(hours: 1)),
      );
    });
    await mount(tester, db, const PeopleScreen());
    await tester.tap(find.byKey(const ValueKey('people-tab-all')));
    await settle(tester);

    final chip = find.text('Best friend forever');
    expect(chip, findsOneWidget);
    expect(tester.getSize(chip).height, lessThan(20));

    final date = find.byWidgetPredicate(
      (w) => w is Text && RegExp(r'^\d\d\D\d\d\D\d{4}$').hasMatch(w.data ?? ''),
    );
    expect(date, findsOneWidget);
    expect(tester.getSize(date).height, lessThan(30)); // two lines = 40

    final inter = tester.widget<Text>(
      find.byKey(ValueKey('person-interactions-$zed')),
    );
    expect(inter.data, '1 · ${longName.substring(0, 20)}…');
    await unmount(tester);
  });

  testWidgets('phone layout stacks the fields', (tester) async {
    // The default 800x600 surface is the phone layout.
    await seed(tester);
    await mount(tester, db, const PeopleScreen());
    expect(find.byKey(const ValueKey('people-header')), findsNothing);
    expect(find.byKey(ValueKey('person-row-$mom')), findsOneWidget);
    expect(find.text('Last contact'), findsOneWidget);
    expect(find.text('Interactions'), findsOneWidget);
    expect(find.text('Days to scheduled'), findsOneWidget);
    // The stacked row is tappable as a whole.
    await tester.tap(find.byKey(ValueKey('person-row-$mom')));
    await settle(tester);
    expect(find.byKey(const ValueKey('person-dialog')), findsOneWidget);
    resetStackedDialogsForTest();
    await unmount(tester);
  });

  testWidgets('empty state', (tester) async {
    desktopView(tester);
    db = newPeopleDb();
    addTearDown(db.close);
    await mount(tester, db, const PeopleScreen());
    expect(find.byKey(const ValueKey('people-empty')), findsOneWidget);
    await unmount(tester);
  });
}
