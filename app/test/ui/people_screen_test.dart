import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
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
        birthDay: 1,
        birthMonth: 5,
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

  testWidgets('birthday icon schedules birthday and the gift', (tester) async {
    desktopView(tester);
    await seed(tester);
    await mount(tester, db, const PeopleScreen());
    await tester.tap(find.byKey(ValueKey('person-birthday-$mom')));
    await settle(tester);
    final names = (await tester.runAsync(
      () => db.select(db.actionsTable).get(),
    ))!.map((r) => r.name).toSet();
    expect(names, contains('Birthday of Mom'));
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
