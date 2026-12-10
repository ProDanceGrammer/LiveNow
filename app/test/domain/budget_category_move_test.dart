import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/budget_service.dart';
import 'package:livenow/domain/postpone_rules.dart';

/// Drag and drop on the categories board: `moveCategoryUndoable` and its undo.
void main() {
  setUpAll(initPostponeTimeZoneData);

  late AppDatabase db;
  late BudgetService b;
  late String food;
  late String fruit;
  late String apples;
  late String rent;

  setUp(() async {
    db = AppDatabase.forTesting(
      NativeDatabase.memory(setup: (raw) => raw.execute('PRAGMA foreign_keys = ON;')),
    );
    b = BudgetService(db);
    food = await b.saveCategory(const CategoryInput(name: 'Food'));
    fruit = await b.saveCategory(CategoryInput(name: 'Fruit', parentId: food));
    apples = await b.saveCategory(CategoryInput(name: 'Apples', parentId: fruit));
    rent = await b.saveCategory(const CategoryInput(name: 'Rent', price: 100));
  });
  tearDown(() => db.close());

  Future<String?> parentOf(String id) async => (await (db.select(
    db.budgetCategoriesTable,
  )..where((t) => t.id.equals(id))).getSingle()).parentId;

  Future<String?> categoryOfTx(String id) async => (await (db.select(
    db.budgetTransactionsTable,
  )..where((t) => t.id.equals(id))).getSingle()).categoryId;

  test('a category moves with its sub-categories; undo puts it back', () async {
    final u = await b.moveCategoryUndoable(fruit, rent);
    expect(await parentOf(fruit), rent);
    expect(await parentOf(apples), fruit, reason: 'children travel along');
    await b.undoCategoryMove(u);
    expect(await parentOf(fruit), food);

    final top = await b.moveCategoryUndoable(fruit, null);
    expect(await parentOf(fruit), isNull);
    await b.undoCategoryMove(top);
    expect(await parentOf(fruit), food);
  });

  test('never under its own sub-category', () async {
    await expectLater(b.moveCategoryUndoable(food, apples), throwsA(isA<BudgetCycleException>()));
    expect(await parentOf(food), isNull);
  });

  test('a target with transactions: refused, or its transactions move into the dragged '
      'leaf; undo restores both exactly', () async {
    final tx1 = await b.createTransaction(categoryId: rent, quantity: 1, unitPrice: 100);
    final tx2 = await b.createTransaction(categoryId: rent, quantity: 1, unitPrice: 90);
    final own = await b.createTransaction(categoryId: apples, quantity: 1, unitPrice: 5);

    await expectLater(b.moveCategoryUndoable(apples, rent), throwsA(isA<BudgetGroupException>()));
    expect(await parentOf(apples), fruit, reason: 'nothing changed');

    final u = await b.moveCategoryUndoable(apples, rent, moveParentTransactions: true);
    expect(await parentOf(apples), rent);
    expect(await categoryOfTx(tx1), apples);
    expect(await categoryOfTx(tx2), apples);
    expect(u.movedTransactionIds.toSet(), {tx1, tx2});

    await b.undoCategoryMove(u);
    expect(await parentOf(apples), fruit);
    expect(await categoryOfTx(tx1), rent);
    expect(await categoryOfTx(tx2), rent);
    expect(await categoryOfTx(own), apples, reason: "the dragged one's own stay");
  });

  test('a dragged group cannot take the transactions of its new parent', () async {
    final tx = await b.createTransaction(categoryId: rent, quantity: 1, unitPrice: 100);
    await expectLater(
      b.moveCategoryUndoable(fruit, rent, moveParentTransactions: true),
      throwsA(isA<BudgetGroupException>()),
    );
    expect(await categoryOfTx(tx), rent, reason: 'rolled back');
    expect(await parentOf(fruit), food);
  });
}
