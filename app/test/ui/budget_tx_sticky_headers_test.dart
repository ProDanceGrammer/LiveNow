import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/action_service.dart';
import 'package:livenow/domain/budget_service.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/dialog_stack.dart';
import 'package:livenow/ui/providers.dart';
import 'package:livenow/ui/screens/budget_screen.dart';

/// Transactions list, "Date, then action": while scrolling, the day header and
/// the action header of the rows under them stay at the top of the list.
void main() {
  setUpAll(initPostponeTimeZoneData);

  late AppDatabase db;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('day and action headers stick to the top while their rows '
      'scroll', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = AppDatabase.forTesting(
      NativeDatabase.memory(
        setup: (raw) => raw.execute('PRAGMA foreign_keys = ON;'),
      ),
    );
    addTearDown(db.close);
    await tester.runAsync(() async {
      final b = BudgetService(db);
      await b.saveAccount(name: 'Euro', currency: 'EUR', rateToBase: 1);
      final cat = await b.saveCategory(const CategoryInput(name: 'Snacks'));
      final actions = ActionService(db);
      for (final (name, day) in [('Market run', 10), ('Cinema night', 9)]) {
        final a = await actions.createAction(
          name: name,
          startAt: DateTime.utc(2026, 3, day, 9),
          endAt: DateTime.utc(2026, 3, day, 10),
        );
        for (var i = 0; i < 15; i++) {
          await b.createTransaction(
            categoryId: cat,
            actionId: a,
            name: '$name $i',
            quantity: 1,
            unitPrice: 1.0 + i,
          );
        }
      }
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: const MaterialApp(home: BudgetScreen()),
      ),
    );
    await settle(tester);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('budget-switch')),
        matching: find.text('Transactions'),
      ),
    );
    await settle(tester);

    final list = find.byType(CustomScrollView).last;
    final listTop = tester.getTopLeft(list).dy;
    // Desktop rows are Draggables (drop onto a category/action), so a drag
    // gesture would pick a row up: scroll the list's position directly.
    Future<void> scrollBy(double dy) async {
      final pos = tester
          .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)).first,
          )
          .position;
      pos.jumpTo(pos.pixels + dy);
      await tester.pump();
    }

    // Into the middle of the first day's rows.
    await scrollBy(500);
    final day = find.textContaining('10 Mar (15)').first;
    final action = find.textContaining('Market run (15)');
    expect(day, findsOneWidget);
    expect(action, findsOneWidget);
    final dayTop = tester.getTopLeft(day).dy;
    final actionTop = tester.getTopLeft(action).dy;
    // The day header is pinned at the top, the action header right under it.
    expect(dayTop - listTop, lessThan(40));
    expect(actionTop, greaterThan(dayTop));
    expect(actionTop - listTop, lessThan(110));

    // Further down, into the second day: its headers replace the first ones.
    await scrollBy(1100);
    final day9 = find.textContaining('9 Mar (15)').first;
    expect(tester.getTopLeft(day9).dy - listTop, lessThan(40));
    expect(find.textContaining('Cinema night (15)'), findsOneWidget);

    resetStackedDialogsForTest();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
