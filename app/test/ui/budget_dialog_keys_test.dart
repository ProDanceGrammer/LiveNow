import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/budget_service.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/dialog_stack.dart';
import 'package:livenow/ui/providers.dart';
import 'package:livenow/ui/widgets/budget_dialogs.dart';

/// Live rates in the transaction dialog; Ctrl+S (save, stay open) and
/// Ctrl+Enter (save, close) in the transaction, category and account dialogs.
void main() {
  setUpAll(initPostponeTimeZoneData);

  late AppDatabase db;
  late String categoryId;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  Future<void> ctrlKey(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// Mounts a button that opens [open]; seeds a USD account (rate 2) and a
  /// category counted in it.
  Future<void> pump(
    WidgetTester tester,
    void Function(BuildContext) open,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = AppDatabase.forTesting(
      NativeDatabase.memory(
        setup: (raw) => raw.execute('PRAGMA foreign_keys = ON;'),
      ),
    );
    addTearDown(() => tester.runAsync(db.close));
    final b = BudgetService(db);
    final acc = (await tester.runAsync(
      () => b.saveAccount(name: 'Dollar', currency: 'USD', rateToBase: 2),
    ))!;
    categoryId = (await tester.runAsync(
      () => b.saveCategory(
        CategoryInput(name: 'Snacks', unitsPerMonth: 1, accountCountId: acc),
      ),
    ))!;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                key: const ValueKey('open'),
                onPressed: () => open(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('open')));
    await settle(tester);
  }

  Future<void> unmount(WidgetTester tester) async {
    resetStackedDialogsForTest();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Future<List<BudgetTransaction>> txRows(WidgetTester t) async =>
      (await t.runAsync(() => db.select(db.budgetTransactionsTable).get()))!;

  testWidgets('a typed rate recalculates the amounts, nothing is written', (
    tester,
  ) async {
    await pump(
      tester,
      (c) => BudgetTransactionDialog.show(c, categoryId: categoryId),
    );
    await tester.enterText(find.byKey(const ValueKey('tx-price')), '10');
    await tester.pump();
    // The rate is units per 1 base: 10 USD at 2 = 5 EUR.
    expect(find.textContaining('5.00 EUR'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('tx-rate-count')), '4');
    await tester.pump();
    expect(find.textContaining('2.50 EUR'), findsOneWidget);
    expect(await txRows(tester), isEmpty);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    await unmount(tester);
  });

  testWidgets('Ctrl+S on a new transaction keeps one row; Ctrl+Enter closes', (
    tester,
  ) async {
    await pump(
      tester,
      (c) => BudgetTransactionDialog.show(c, categoryId: categoryId),
    );
    await tester.enterText(find.byKey(const ValueKey('tx-price')), '10');
    await ctrlKey(tester, LogicalKeyboardKey.keyS);
    var rows = await txRows(tester);
    expect(rows, hasLength(1));
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('Saved'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('tx-quantity')), '4');
    await ctrlKey(tester, LogicalKeyboardKey.keyS);
    rows = await txRows(tester);
    expect(rows, hasLength(1));
    expect(rows.single.quantity, 4);

    await ctrlKey(tester, LogicalKeyboardKey.enter);
    expect(find.byType(AlertDialog), findsNothing);
    expect(await txRows(tester), hasLength(1));
    await unmount(tester);
  });

  testWidgets('Ctrl+S on a new category creates it once; Ctrl+Enter closes', (
    tester,
  ) async {
    await pump(tester, (c) => BudgetCategoryDialog.show(c));
    await tester.enterText(
      find.byKey(const ValueKey('category-name')),
      'Fresh',
    );
    await ctrlKey(tester, LogicalKeyboardKey.keyS);
    Future<int> fresh() async => (await tester.runAsync(
      () => db.select(db.budgetCategoriesTable).get(),
    ))!.where((c) => c.name.startsWith('Fresh')).length;
    expect(await fresh(), 1);
    expect(find.byType(AlertDialog), findsOneWidget);
    await ctrlKey(tester, LogicalKeyboardKey.keyS);
    expect(await fresh(), 1);
    await ctrlKey(tester, LogicalKeyboardKey.enter);
    expect(find.byType(AlertDialog), findsNothing);
    expect(await fresh(), 1);
    await unmount(tester);
  });

  testWidgets('account: Ctrl+S, a changed rate, Ctrl+Enter = one account', (
    tester,
  ) async {
    await pump(tester, (c) => BudgetAccountDialog.show(c));
    await tester.enterText(find.byKey(const ValueKey('account-name')), 'Gold');
    await tester.enterText(find.byKey(const ValueKey('account-currency')), 'XAU');
    await ctrlKey(tester, LogicalKeyboardKey.keyS);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('account-rate')), '7');
    await ctrlKey(tester, LogicalKeyboardKey.enter);
    expect(find.byType(AlertDialog), findsNothing);
    final gold = (await tester.runAsync(
      () => db.select(db.budgetAccountsTable).get(),
    ))!.where((a) => a.name == 'Gold').toList();
    expect(gold, hasLength(1));
    expect(gold.single.rateToBase, 7);
    await unmount(tester);
  });
}
