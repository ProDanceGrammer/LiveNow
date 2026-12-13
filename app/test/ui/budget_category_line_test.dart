import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/budget_rules.dart' show BudgetUnit;
import 'package:livenow/domain/budget_service.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/budget_category_rows.dart';

void main() {
  setUpAll(initPostponeTimeZoneData);

  late AppDatabase db;
  late BudgetService budget;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    budget = BudgetService(db);
  });
  tearDown(() => db.close());

  Future<Map<String, BudgetCategory>> all() async => {
    for (final c in await db.select(db.budgetCategoriesTable).get()) c.id: c,
  };

  test('a parent without a price shows its children\'s average', () async {
    final id = await budget.saveCategory(
      const CategoryInput(
        name: 'Chicken',
        unit: BudgetUnit.piece,
        unitsPerMonth: 9,
        frequencyMonths: 3,
      ),
    );
    final c = (await all())[id]!;
    expect(
      categoryLine(c, averagePrice: 6.5),
      'avg 6.5 × 9 per piece each 3 months',
    );
    // No average known: no amount, as before.
    expect(categoryLine(c), 'each 3 months');
  });

  test('a % category names its source with the source\'s own data', () async {
    final salary = await budget.saveCategory(
      CategoryInput(
        name: 'Salary',
        isIncome: true,
        price: 12500,
        unitsPerMonth: 1,
        frequencyMonths: 1,
        endDate: DateTime.utc(2027, 7, 27, 9),
      ),
    );
    final tax = await budget.saveCategory(
      CategoryInput(
        name: 'Tax',
        unit: BudgetUnit.percentPerMonth,
        percent: 5,
        countPercentOfId: salary,
      ),
    );
    final byId = await all();
    final c = byId[tax]!;
    expect(percentSourceOf(c, byId)?.id, salary);
    final line = categoryLine(c, percentOf: percentSourceOf(c, byId))!;
    expect(line, startsWith('5% per month of Salary ('));
    expect(line, contains('12500 × 1 per month'));
    expect(line, contains('each month'));
    expect(line, contains('until 27 Jul'));
    // Without the source: the percent alone, as before.
    expect(categoryLine(c), '5% per month');
    // Any other unit has no source.
    expect(percentSourceOf(byId[salary]!, byId), isNull);
  });

  test('a % category whose source has no data names only the source', () async {
    final src = await budget.saveCategory(const CategoryInput(name: 'Bonus'));
    final pct = await budget.saveCategory(
      CategoryInput(
        name: 'Gift share',
        unit: BudgetUnit.percentPerMonth,
        percent: 10,
        countPercentOfId: src,
      ),
    );
    final byId = await all();
    expect(
      categoryLine(byId[pct]!, percentOf: percentSourceOf(byId[pct]!, byId)),
      '10% per month of Bonus',
    );
  });
}
