import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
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

/// Transactions list, default grouping "Date, then action": day headers, the
/// actions inside a day, "No action" last, the sums in the value columns and the
/// clickable Categories column.
void main() {
  setUpAll(initPostponeTimeZoneData);

  late AppDatabase db;
  late String txA, txB, txC, actionA, actionB;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester) async {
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
      actionA = await actions.createAction(
        name: 'Market run',
        startAt: DateTime.utc(2026, 3, 10, 9),
        endAt: DateTime.utc(2026, 3, 10, 10),
      );
      actionB = await actions.createAction(
        name: 'Cinema night',
        startAt: DateTime.utc(2026, 3, 9, 18),
        endAt: DateTime.utc(2026, 3, 9, 20),
      );
      txA = await b.createTransaction(
        categoryId: cat,
        actionId: actionA,
        name: 'Apples',
        quantity: 1,
        unitPrice: 30,
      );
      txB = await b.createTransaction(
        categoryId: cat,
        actionId: actionB,
        name: 'Popcorn',
        quantity: 1,
        unitPrice: 12,
      );
      txC = await b.createTransaction(
        categoryId: cat,
        name: 'Loose coin',
        quantity: 1,
        unitPrice: 5,
        date: DateTime.utc(2026, 3, 10, 12),
      );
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
  }

  Future<void> unmount(WidgetTester tester) async {
    resetStackedDialogsForTest();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('days, then actions, then "No action"; no action line on tiles', (
    tester,
  ) async {
    await pump(tester);
    final day10 = find.textContaining('10 Mar');
    final day9 = find.textContaining('9 Mar');
    expect(day10, findsWidgets);
    expect(day9, findsWidgets);
    // Newest day first; inside it the action, then "No action".
    final y10 = tester.getTopLeft(find.textContaining('10 Mar (2)').first).dy;
    final yMarket = tester.getTopLeft(find.textContaining('Market run (1)')).dy;
    final yNone = tester.getTopLeft(find.textContaining('No action (1)')).dy;
    final y9 = tester.getTopLeft(find.textContaining('9 Mar (1)').first).dy;
    final yCinema = tester.getTopLeft(find.textContaining('Cinema night (1)')).dy;
    expect(y10, lessThan(yMarket));
    expect(yMarket, lessThan(yNone));
    expect(yNone, lessThan(y9));
    expect(y9, lessThan(yCinema));
    // The tile no longer carries the action; the header has an open button.
    final tile = find.byKey(ValueKey('budget-tx-$txA'));
    expect(
      find.descendant(of: tile, matching: find.text('Market run')),
      findsNothing,
    );
    expect(find.byKey(ValueKey('budget-tx-action-$actionA')), findsOneWidget);
    expect(find.byKey(ValueKey('budget-tx-action-$actionB')), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('rows sit right of their action header; "Add transaction" opens '
      'a new transaction linked to that action', (tester) async {
    await pump(tester);
    // The tile's card starts right of the action header's chevron column.
    final header = tester
        .getTopLeft(find.textContaining('Market run (1)'))
        .dx;
    final tileLeft = tester.getTopLeft(find.byKey(ValueKey('budget-tx-$txA'))).dx;
    expect(tileLeft, greaterThan(header - 32));
    expect(tileLeft, greaterThan(28)); // not at the list's own margin any more

    await tester.tap(find.byKey(ValueKey('budget-tx-action-add-$actionA')));
    await settle(tester);
    expect(find.text('New transaction'), findsOneWidget);
    // Linked: the action's date line replaces the date picker.
    expect(find.byKey(const ValueKey('tx-action-date')), findsOneWidget);
    expect(find.textContaining('Market run'), findsWidgets);
    await unmount(tester);
  });

  testWidgets('dragging a row onto another action\'s header links it there; '
      'Undo puts it back', (tester) async {
    await pump(tester);
    final from = tester.getCenter(find.byKey(ValueKey('budget-tx-$txA')));
    final to = tester.getCenter(find.textContaining('Cinema night (1)'));
    final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    // Small steps: the drag starts after the slop, then travels.
    for (var i = 1; i <= 20; i++) {
      await g.moveTo(Offset.lerp(from, to, i / 20)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await settle(tester);
    Future<String?> actionOf(String id) async => (await tester.runAsync(
      () => (db.select(db.budgetTransactionsTable)
            ..where((t) => t.id.equals(id)))
          .getSingle(),
    ))!.actionId;
    expect(await actionOf(txA), actionB);
    expect(find.textContaining('Cinema night (2)'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(await actionOf(txA), actionA);
    await unmount(tester);
  });

  testWidgets('wide: rate columns left of Categories; hidden when narrower',
      (tester) async {
    await pump(tester);
    expect(find.byKey(const ValueKey('tx-col-rate-count')), findsOneWidget);
    expect(find.byKey(const ValueKey('tx-col-rate-use')), findsOneWidget);
    final rate = find.byKey(ValueKey('tx-rate-count-$txA'));
    expect(rate, findsOneWidget);
    // This category has no accounts: no rate.
    expect((tester.widget<Text>(rate)).data, '—');
    // Left of the Categories column.
    expect(
      tester.getTopLeft(rate).dx,
      lessThan(tester.getTopLeft(find.byKey(const ValueKey('tx-col-rate-use'))).dx + 1),
    );

    tester.view.physicalSize = const Size(1100, 900);
    await tester.pump();
    expect(find.byKey(const ValueKey('tx-col-rate-count')), findsNothing);
    expect(find.byKey(ValueKey('tx-rate-count-$txA')), findsNothing);
    await unmount(tester);
  });

  testWidgets('a group\'s Main sum sits in the tiles\' Main column', (
    tester,
  ) async {
    await pump(tester);
    final sums = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('tx-sum-d:') &&
          (w.key as ValueKey<String>).value.endsWith('|$actionA-main'),
    );
    expect(sums, findsOneWidget);
    // The tile's last two texts are its Main value and its Balance after.
    final tileTexts = find.descendant(
      of: find.byKey(ValueKey('budget-tx-$txA')),
      matching: find.byType(Text),
    );
    final n = tileTexts.evaluate().length;
    expect(
      tester.getTopRight(sums).dx,
      moreOrLessEquals(tester.getTopRight(tileTexts.at(n - 2)).dx, epsilon: 0.5),
    );
    // The group's balance cell sits in the tiles' Balance column.
    final balance = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('tx-sum-d:') &&
          (w.key as ValueKey<String>).value.endsWith('|$actionA-balance'),
    );
    expect(
      tester.getTopRight(balance).dx,
      moreOrLessEquals(tester.getTopRight(tileTexts.last).dx, epsilon: 0.5),
    );
    await unmount(tester);
    expect(txB, isNotEmpty);
    expect(txC, isNotEmpty);
  });

  testWidgets('a click on the category opens its dialog, not the transaction', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byKey(ValueKey('budget-tx-category-$txA')));
    await settle(tester);
    expect(find.byKey(const ValueKey('category-name')), findsOneWidget);
    expect(find.byKey(const ValueKey('tx-delete')), findsNothing);
    await unmount(tester);
  });
}
