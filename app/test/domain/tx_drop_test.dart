import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/core/local_time.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/action_service.dart';
import 'package:livenow/domain/budget_service.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/domain/tx_drop_rules.dart';

AppDatabase _db() => AppDatabase.forTesting(
  NativeDatabase.memory(
    setup: (raw) => raw.execute('PRAGMA foreign_keys = ON;'),
  ),
);

/// Noon UTC: the same calendar day in any app time zone used in tests.
DateTime _day(int month, int day, [int hour = 12]) =>
    DateTime.utc(2026, month, day, hour);

void main() {
  setUpAll(initPostponeTimeZoneData);

  late AppDatabase db;
  late BudgetService b;
  late String lira;
  late String euro;
  late String food;
  late String fuel;
  late String market;
  late String cinema;

  setUp(() async {
    db = _db();
    b = BudgetService(db);
    lira = await b.saveAccount(name: 'Lira', currency: 'TRY', rateToBase: 50);
    euro = await b.saveAccount(name: 'Euro', currency: 'EUR', rateToBase: 1);
    food = await b.saveCategory(
      CategoryInput(name: 'Food', price: 10, accountCountId: lira, accountUseId: lira),
    );
    fuel = await b.saveCategory(
      CategoryInput(name: 'Fuel', price: 10, accountCountId: euro, accountUseId: euro),
    );
    final a = ActionService(db);
    market = await a.createAction(
      name: 'Market',
      startAt: _day(10, 8, 9),
      endAt: _day(10, 8, 10),
    );
    cinema = await a.createAction(
      name: 'Cinema',
      startAt: _day(10, 10, 18),
      endAt: _day(10, 10, 20),
    );
  });
  tearDown(() => db.close());

  Future<BudgetTransaction> row(String id) => (db.select(
    db.budgetTransactionsTable,
  )..where((t) => t.id.equals(id))).getSingle();

  group('txDropChanges', () {
    test('same group = refused; a day header only for unlinked ones', () {
      expect(
        txDropChanges(TxDrop.action('a'), actionId: 'a', categoryId: null, date: _day(1, 1)),
        isFalse,
      );
      expect(
        txDropChanges(TxDrop.action('b'), actionId: 'a', categoryId: null, date: _day(1, 1)),
        isTrue,
      );
      expect(
        txDropChanges(TxDrop.day(_day(1, 2)), actionId: 'a', categoryId: null, date: _day(1, 1)),
        isFalse,
      );
      expect(
        txDropChanges(TxDrop.day(_day(1, 2)), actionId: null, categoryId: null, date: _day(1, 1)),
        isTrue,
      );
      expect(
        txDropChanges(TxDrop.day(_day(1, 1, 18)), actionId: null, categoryId: null, date: _day(1, 1)),
        isFalse,
      );
      expect(
        txDropChanges(const TxDrop.unlink(), actionId: null, categoryId: null, date: _day(1, 1)),
        isFalse,
      );
      expect(
        txDropChanges(TxDrop.category('c'), actionId: null, categoryId: 'c', date: _day(1, 1)),
        isFalse,
      );
    });
  });

  group('dropTransaction', () {
    test('onto another action: linked to it; Undo restores the row', () async {
      final id = await b.createTransaction(categoryId: food, actionId: market);
      final before = await row(id);
      final undo = await b.dropTransaction(id, TxDrop.action(cinema));
      expect((await row(id)).actionId, cinema);
      await b.restoreTransaction(undo!);
      expect(await row(id), before);
    });

    test('onto "No action": unlinked, keeps the date its action gave',
        () async {
      final id = await b.createTransaction(categoryId: food, actionId: market);
      await b.dropTransaction(id, const TxDrop.unlink());
      final r = await row(id);
      expect(r.actionId, isNull);
      expect(r.occurredAt, '2026-10-08T09:00:00.000000Z');
    });

    test('onto another day\'s "No action": unlinked, that day, same time',
        () async {
      final id = await b.createTransaction(categoryId: food, actionId: market);
      await b.dropTransaction(id, TxDrop.unlink(day: _day(10, 12)));
      final r = await row(id);
      expect(r.actionId, isNull);
      final moved = DateTime.parse(r.occurredAt);
      expect(localDayStart(moved), localDayStart(_day(10, 12)));
      expect(moved.difference(localDayStart(moved)),
          _day(10, 8, 9).difference(localDayStart(_day(10, 8, 9))));
    });

    test('onto a day header: an unlinked one moves there, same time',
        () async {
      final id = await b.createTransaction(categoryId: food, date: _day(10, 3, 7));
      await b.dropTransaction(id, TxDrop.day(_day(10, 5)));
      final moved = DateTime.parse((await row(id)).occurredAt);
      expect(localDayStart(moved), localDayStart(_day(10, 5)));
      expect(moved.difference(localDayStart(moved)),
          _day(10, 3, 7).difference(localDayStart(_day(10, 3, 7))));
    });

    test('onto another category: accounts and rates follow it', () async {
      final id = await b.createTransaction(categoryId: food, date: _day(10, 3));
      await b.dropTransaction(id, TxDrop.category(fuel));
      final r = await row(id);
      expect(r.categoryId, fuel);
      expect(r.accountCountId, euro);
      expect(r.accountUseId, euro);
      expect(r.rateCount, 1);
    });
  });
}
