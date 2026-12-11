import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/budget_service.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/dialog_stack.dart';
import 'package:livenow/ui/providers.dart';
import 'package:livenow/ui/screens/budget_screen.dart';

/// Transactions list: the "Balance after" column (the account's balance right
/// after each transaction, in the account's currency) on rows, groups and the
/// Total.
void main() {
  setUpAll(initPostponeTimeZoneData);

  late AppDatabase db;
  late String tx1, tx2, tx3;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester, {double width = 1400}) async {
    tester.view.physicalSize = Size(width, 900);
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
      final eur = await b.saveAccount(
        name: 'Euro',
        currency: 'EUR',
        rateToBase: 1,
        openingBalance: 100,
      );
      final snacks = await b.saveCategory(
        CategoryInput(name: 'Snacks', accountCountId: eur, accountUseId: eur),
      );
      final salary = await b.saveCategory(
        CategoryInput(
          name: 'Salary',
          isIncome: true,
          accountCountId: eur,
          accountUseId: eur,
        ),
      );
      tx1 = await b.createTransaction(
        categoryId: snacks,
        name: 'Chips',
        quantity: 1,
        unitPrice: 30,
        date: DateTime.utc(2026, 3, 8, 12),
      );
      tx2 = await b.createTransaction(
        categoryId: salary,
        name: 'Pay',
        quantity: 1,
        unitPrice: 50,
        date: DateTime.utc(2026, 3, 9, 12),
      );
      tx3 = await b.createTransaction(
        categoryId: snacks,
        name: 'Gum',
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

  String balanceOf(WidgetTester tester, String txId) => tester
      .widgetList<Text>(
        find.descendant(
          of: find.byKey(ValueKey('budget-tx-balance-$txId')),
          matching: find.byType(Text),
        ),
      )
      .map((t) => t.data)
      .whereType<String>()
      .single;

  testWidgets('each row shows the balance after it; the Total the last one', (
    tester,
  ) async {
    await pump(tester);
    // Opening 100: -30 -> 70, +50 -> 120, -5 -> 115.
    expect(balanceOf(tester, tx1), '70.00 EUR');
    expect(balanceOf(tester, tx2), '120.00 EUR');
    expect(balanceOf(tester, tx3), '115.00 EUR');
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('tx-sum-total-balance')))
          .data,
      '115.00 EUR',
    );
    // A day group shows the balance after its last transaction.
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('tx-sum-d:9 Mar-balance')))
          .data,
      '120.00 EUR',
    );
    await unmount(tester);
  });

  testWidgets('a narrow wide window leaves the column out', (tester) async {
    await pump(tester, width: 1000);
    expect(find.byKey(ValueKey('budget-tx-balance-$tx1')), findsNothing);
    await unmount(tester);
  });
}
