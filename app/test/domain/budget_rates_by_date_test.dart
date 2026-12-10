import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/action_service.dart';
import 'package:livenow/domain/budget_service.dart';
import 'package:livenow/domain/postpone_rules.dart';

AppDatabase _db() => AppDatabase.forTesting(
  NativeDatabase.memory(
    setup: (raw) => raw.execute('PRAGMA foreign_keys = ON;'),
  ),
);

DateTime _day(int month, int day) => DateTime.utc(2026, month, day, 12);

void main() {
  setUpAll(initPostponeTimeZoneData);

  late AppDatabase db;
  late BudgetService b;
  late String lira;
  late String euro;
  late String food;

  setUp(() async {
    db = _db();
    b = BudgetService(db);
    lira = await b.saveAccount(name: 'Lira', currency: 'TRY', rateToBase: 50);
    euro = await b.saveAccount(name: 'Euro', currency: 'EUR', rateToBase: 1);
    food = await b.saveCategory(
      CategoryInput(
        name: 'Food',
        price: 10,
        accountCountId: lira,
        accountUseId: lira,
      ),
    );
  });
  tearDown(() => db.close());

  Future<BudgetTransaction> row(String id) => (db.select(
    db.budgetTransactionsTable,
  )..where((t) => t.id.equals(id))).getSingle();

  /// A transaction with a typed rate that does NOT move the account's current
  /// rate (so the history of rates is under the test's control).
  Future<String> txAt(DateTime date, double rate, {String? categoryId}) =>
      b.createTransaction(
        categoryId: categoryId ?? food,
        date: date,
        rateCount: rate,
        rateInteract: rate,
        updateAccountRate: false,
      );

  group('default rate by date', () {
    test('a back-dated transaction takes the rate of the newest earlier '
        'one, not the latest', () async {
      await txAt(_day(9, 1), 40);
      await txAt(_day(10, 1), 42);
      await txAt(_day(12, 9), 48);
      final id = await b.createTransaction(categoryId: food, date: _day(10, 10));
      final r = await row(id);
      expect(r.rateCount, 42);
      expect(r.rateInteract, 42);
    });

    test('the newest transaction also takes the earlier day\'s rate, not the '
        'account\'s current one', () async {
      await txAt(_day(10, 1), 42);
      final id = await b.createTransaction(categoryId: food, date: _day(12, 9));
      expect((await row(id)).rateCount, 42);
    });

    test('nothing before it: the current rate', () async {
      await txAt(_day(12, 1), 48);
      final id = await b.createTransaction(categoryId: food, date: _day(1, 5));
      expect((await row(id)).rateCount, 50);
    });

    test('a linked action\'s start is the date that counts', () async {
      await txAt(_day(9, 1), 40);
      await txAt(_day(12, 1), 48);
      final actionId = await ActionService(db).createAction(
        name: 'Market',
        startAt: _day(10, 10),
        endAt: _day(10, 10).add(const Duration(hours: 1)),
      );
      final id = await b.createTransaction(categoryId: food, actionId: actionId);
      expect((await row(id)).rateCount, 40);
    });

    test('a same-day sibling never sets the rate: the newest EARLIER day '
        'does', () async {
      final actionId = await ActionService(db).createAction(
        name: 'Market',
        startAt: _day(10, 8),
        endAt: _day(10, 8).add(const Duration(hours: 1)),
      );
      await txAt(_day(10, 1), 42);
      // A wrong rate on the same action (same day).
      await b.createTransaction(
        categoryId: food,
        actionId: actionId,
        rateCount: 99,
        rateInteract: 99,
        updateAccountRate: false,
      );
      // Same day, another time: ignored too.
      await txAt(_day(10, 8).subtract(const Duration(hours: 2)), 77);
      final id = await b.createTransaction(categoryId: food, actionId: actionId);
      expect((await row(id)).rateCount, 42);
    });

    test('clearing a rate on a saved transaction re-picks the default', () async {
      await txAt(_day(10, 1), 42);
      final id = await b.createTransaction(
        categoryId: food,
        date: _day(10, 10),
        rateCount: 99,
        rateInteract: 99,
        updateAccountRate: false,
      );
      await b.updateTransaction(id, resetRateCount: true);
      final r = await row(id);
      expect(r.rateCount, 42);
      expect(r.rateInteract, 99); // the other side was not cleared
    });

    test('the account counts in either role', () async {
      final other = await b.saveCategory(
        CategoryInput(name: 'Other', price: 1, accountCountId: euro, accountUseId: lira),
      );
      // Lira only as the USE account of this one, at 41.
      await b.createTransaction(
        categoryId: other,
        date: _day(10, 1),
        rateCount: 1,
        rateInteract: 41,
        updateAccountRate: false,
      );
      await txAt(_day(12, 1), 48);
      final id = await b.createTransaction(categoryId: food, date: _day(10, 10));
      expect((await row(id)).rateCount, 41);
    });

    test('a typed rate still wins and becomes the current rate', () async {
      await txAt(_day(10, 1), 42);
      await txAt(_day(12, 1), 48);
      final id = await b.createTransaction(
        categoryId: food,
        date: _day(10, 10),
        rateCount: 43,
      );
      expect((await row(id)).rateCount, 43);
      final acc = await (db.select(
        db.budgetAccountsTable,
      )..where((t) => t.id.equals(lira))).getSingle();
      expect(acc.rateToBase, 43);
    });
  });

  test('duplicating a category copies its settings, not its transactions',
      () async {
    await txAt(_day(10, 1), 42);
    final copyId = await b.duplicateCategory(food);
    final copy = await (db.select(
      db.budgetCategoriesTable,
    )..where((t) => t.id.equals(copyId!))).getSingle();
    expect(copy.name, 'Food (copy)');
    expect(copy.price, 10);
    expect(copy.accountCountId, lira);
    expect(copy.accountUseId, lira);
    final txs = await (db.select(
      db.budgetTransactionsTable,
    )..where((t) => t.categoryId.equals(copyId!))).get();
    expect(txs, isEmpty);
    // Undo = delete the copy.
    await b.deleteCategory(copyId!);
    expect(await b.duplicateCategory('missing'), isNull);
  });

  group('a category\'s account change moves its transactions', () {
    CategoryInput foodWith(String count, String use) => CategoryInput(
      id: food,
      name: 'Food',
      price: 10,
      accountCountId: count,
      accountUseId: use,
    );

    test('accounts follow, the moved side\'s rate is re-picked; Undo puts '
        'everything back', () async {
      final a = await txAt(_day(10, 1), 42);
      final before = await row(a);
      final res = await b.saveCategoryMovingTransactions(foodWith(lira, euro));
      expect(res.moved?.count, 1);
      final after = await row(a);
      expect(after.accountCountId, lira);
      expect(after.rateCount, 42); // the counting side did not move
      expect(after.accountUseId, euro);
      expect(after.rateInteract, 1); // euro's rate

      await b.undoAccountMove(res.moved!);
      final back = await row(a);
      expect(back.accountUseId, before.accountUseId);
      expect(back.rateInteract, before.rateInteract);
      // The category itself keeps the new account.
      final cat = await (db.select(
        db.budgetCategoriesTable,
      )..where((t) => t.id.equals(food))).getSingle();
      expect(cat.accountUseId, euro);
    });

    test('other categories and unchanged accounts move nothing', () async {
      final other = await b.saveCategory(
        CategoryInput(name: 'Other', price: 1, accountCountId: lira, accountUseId: lira),
      );
      final o = await txAt(_day(10, 1), 42, categoryId: other);
      final same = await b.saveCategoryMovingTransactions(foodWith(lira, lira));
      expect(same.moved, isNull);
      await b.saveCategoryMovingTransactions(foodWith(euro, euro));
      expect((await row(o)).accountCountId, lira);
    });

    test('a transaction re-saved after its category changed account follows '
        'it', () async {
      final a = await txAt(_day(10, 1), 42);
      // The category moves WITHOUT its transactions (as before this change,
      // or via another device): the row still has the old account.
      await (db.update(db.budgetCategoriesTable)..where((t) => t.id.equals(food)))
          .write(const BudgetCategoriesTableCompanion());
      await db.customStatement(
        'UPDATE budget_categories SET account_use_id = ? WHERE id = ?',
        [euro, food],
      );
      await b.updateTransaction(a, name: 'Lunch');
      final r = await row(a);
      expect(r.accountUseId, euro);
      expect(r.rateInteract, 1);
      expect(r.accountCountId, lira);
      expect(r.rateCount, 42);
    });
  });
}
