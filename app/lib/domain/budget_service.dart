import 'package:drift/drift.dart';

import '../core/data_exceptions.dart';
import '../core/ids.dart';
import '../core/local_time.dart';
import '../core/number_rules.dart';
import '../core/text_rules.dart';
import '../core/time_codec.dart';
import '../data/database.dart';
import 'budget_rules.dart';
import 'name_sort.dart';
import 'tx_drop_rules.dart';

/// A parent/percent link that would close a loop.
class BudgetCycleException implements Exception {
  const BudgetCycleException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Only categories WITHOUT sub-categories can hold transactions. Thrown when a
/// category that has transactions is about to get its first child (the UI asks
/// to move them, then retries) or when a transaction targets a group.
class BudgetGroupException implements Exception {
  const BudgetGroupException(this.categoryId, this.message);
  final String categoryId;
  final String message;
  @override
  String toString() => message;
}

class BudgetSettings {
  const BudgetSettings({
    this.baseCurrency = 'EUR',
    this.periodMonths = kDefaultPeriodMonths,
    this.tolerance = kDefaultTolerance,
    this.showUrgency = false,
  });

  final String baseCurrency;
  final int periodMonths;
  final double tolerance;

  /// Urgency colours and numbers on categories and transactions (off by
  /// default).
  final bool showUrgency;
}

/// The transactions a category's account change moved, as they were before
/// ([BudgetService.undoAccountMove]).
class AccountMoveUndo {
  const AccountMoveUndo(this.before);
  final List<BudgetTransaction> before;
  int get count => before.length;
}

/// What [BudgetService.moveCategoryUndoable] changed, for undo: the category's
/// old parent and the transactions it took over from its new parent.
class CategoryMoveUndo {
  const CategoryMoveUndo({
    required this.categoryId,
    required this.oldParentId,
    required this.newParentId,
    this.movedTransactionIds = const [],
  });

  final String categoryId;
  final String? oldParentId;
  final String? newParentId;

  /// The new parent's own transactions, moved into the category (a group
  /// cannot hold them); undo puts them back.
  final List<String> movedTransactionIds;
}

/// Everything [BudgetService.deleteCategory] changed, for undo.
class CategoryDeleteUndo {
  const CategoryDeleteUndo({
    required this.category,
    required this.childIds,
    required this.percentDependentIds,
    required this.transactionIds,
  });

  final BudgetCategory category;
  final List<String> childIds;
  final List<String> percentDependentIds;
  final List<String> transactionIds;
}

/// Everything [BudgetService.deleteAccount] changed, for undo.
class AccountDeleteUndo {
  const AccountDeleteUndo({
    required this.account,
    required this.countCategoryIds,
    required this.useCategoryIds,
    required this.countTransactionIds,
    required this.useTransactionIds,
  });

  final BudgetAccount account;
  final List<String> countCategoryIds;
  final List<String> useCategoryIds;
  final List<String> countTransactionIds;
  final List<String> useTransactionIds;
}

/// Editable fields of a category (id null = new).
class CategoryInput {
  const CategoryInput({
    this.id,
    required this.name,
    this.isIncome = false,
    this.oneTime = false,
    this.unit = BudgetUnit.month,
    this.endDate,
    this.price,
    this.percent,
    this.frequencyMonths,
    this.unitsPerMonth,
    this.parentId,
    this.countPercentOfId,
    this.accountCountId,
    this.accountUseId,
  });

  final String? id;
  final String name;
  final bool isIncome;
  final bool oneTime;
  final BudgetUnit unit;
  final DateTime? endDate;
  final double? price;
  final double? percent;
  final double? frequencyMonths;
  final double? unitsPerMonth;
  final String? parentId;
  final String? countPercentOfId;
  final String? accountCountId;
  final String? accountUseId;
}

/// Budget CRUD and the rules that need the database. The numbers themselves
/// (plan/fact/balance) are computed by the pure `budget_rules.dart`.
class BudgetService {
  BudgetService(this.db);

  final AppDatabase db;

  // ---- settings -------------------------------------------------------------

  Future<BudgetSettings> settings() async {
    final rows = await db.select(db.budgetSettingsTable).get();
    final map = {for (final r in rows) r.key: r.value};
    return settingsFromMap(map);
  }

  static BudgetSettings settingsFromMap(Map<String, String> map) {
    final months = int.tryParse(map['period_months'] ?? '');
    final tol = double.tryParse(map['tolerance'] ?? '');
    final base = (map['base_currency'] ?? '').trim();
    return BudgetSettings(
      baseCurrency: base.isEmpty ? 'EUR' : base,
      periodMonths: months != null && months > 0
          ? months
          : kDefaultPeriodMonths,
      tolerance: tol != null && tol >= 0 ? tol : kDefaultTolerance,
      showUrgency: map['show_urgency'] == '1',
    );
  }

  Future<void> saveSettings(BudgetSettings s) async {
    Future<void> put(String key, String value) => db
        .into(db.budgetSettingsTable)
        .insertOnConflictUpdate(
          BudgetSettingsTableCompanion.insert(key: key, value: value),
        );
    await db.transaction(() async {
      await put('base_currency', s.baseCurrency.trim().toUpperCase());
      await put('period_months', '${s.periodMonths < 1 ? 1 : s.periodMonths}');
      await put('tolerance', '${s.tolerance < 0 ? 0 : s.tolerance}');
      await put('show_urgency', s.showUrgency ? '1' : '0');
    });
  }

  // ---- accounts -------------------------------------------------------------

  Future<String> saveAccount({
    String? id,
    required String name,
    String? type,
    required String currency,
    required double rateToBase,
    double openingBalance = 0,

    /// The picture (base64 PNG): absent = leave as it is, `Value(null)` =
    /// remove it.
    Value<String?> icon = const Value.absent(),
  }) async {
    rateToBase = checkNumber(rateToBase, 'exchange rate', positive: true);
    openingBalance = checkNumber(openingBalance, 'opening balance');
    final now = dateTimeToDb(DateTime.now())!;
    final cleanType = type == null || type.trim().isEmpty ? null : type.trim();
    final code = currency.trim().toUpperCase();
    if (id == null) {
      final newAccountId = newId();
      await db
          .into(db.budgetAccountsTable)
          .insert(
            BudgetAccountsTableCompanion.insert(
              id: newAccountId,
              name: requireName(name, what: 'account name'),
              type: Value(cleanType),
              currency: code,
              rateToBase: Value(rateToBase),
              openingBalance: Value(openingBalance),
              icon: icon,
              createdAt: now,
              updatedAt: now,
            ),
          );
      return newAccountId;
    }
    final changed = await (db.update(
      db.budgetAccountsTable,
    )..where((t) => t.id.equals(id))).write(
      BudgetAccountsTableCompanion(
        name: Value(requireName(name, what: 'account name')),
        type: Value(cleanType),
        currency: Value(code),
        rateToBase: Value(rateToBase),
        openingBalance: Value(openingBalance),
        icon: icon,
        updatedAt: Value(now),
      ),
    );
    if (changed == 0) {
      throw const MissingRowException('That account no longer exists.');
    }
    return id;
  }

  Future<AccountDeleteUndo?> deleteAccount(String id) {
    return db.transaction(() async {
      final account = await (db.select(
        db.budgetAccountsTable,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (account == null) return null;
      Future<List<String>> ids(
        TableInfo<Table, dynamic> table,
        GeneratedColumn<String> column,
      ) async {
        final rows = await db
            .customSelect(
              'SELECT id FROM ${table.actualTableName} WHERE ${column.name} = ?',
              variables: [Variable.withString(id)],
            )
            .get();
        return rows.map((r) => r.read<String>('id')).toList();
      }

      final undo = AccountDeleteUndo(
        account: account,
        countCategoryIds: await ids(
          db.budgetCategoriesTable,
          db.budgetCategoriesTable.accountCountId,
        ),
        useCategoryIds: await ids(
          db.budgetCategoriesTable,
          db.budgetCategoriesTable.accountUseId,
        ),
        countTransactionIds: await ids(
          db.budgetTransactionsTable,
          db.budgetTransactionsTable.accountCountId,
        ),
        useTransactionIds: await ids(
          db.budgetTransactionsTable,
          db.budgetTransactionsTable.accountUseId,
        ),
      );
      // Explicit, because ON DELETE SET NULL needs foreign keys enabled.
      await (db.update(
        db.budgetCategoriesTable,
      )..where((t) => t.accountCountId.equals(id))).write(
        const BudgetCategoriesTableCompanion(accountCountId: Value(null)),
      );
      await (db.update(
        db.budgetCategoriesTable,
      )..where((t) => t.accountUseId.equals(id))).write(
        const BudgetCategoriesTableCompanion(accountUseId: Value(null)),
      );
      await (db.update(
        db.budgetTransactionsTable,
      )..where((t) => t.accountCountId.equals(id))).write(
        const BudgetTransactionsTableCompanion(accountCountId: Value(null)),
      );
      await (db.update(
        db.budgetTransactionsTable,
      )..where((t) => t.accountUseId.equals(id))).write(
        const BudgetTransactionsTableCompanion(accountUseId: Value(null)),
      );
      await (db.delete(
        db.budgetAccountsTable,
      )..where((t) => t.id.equals(id))).go();
      return undo;
    });
  }

  Future<void> undoDeleteAccount(AccountDeleteUndo undo) {
    return db.transaction(() async {
      final back = await (db.select(db.budgetAccountsTable)
            ..where((t) => t.id.equals(undo.account.id)))
          .getSingleOrNull();
      if (back != null) return; // already restored
      await db.into(db.budgetAccountsTable).insert(undo.account);
      final id = undo.account.id;
      await (db.update(db.budgetCategoriesTable)
            ..where((t) => t.id.isIn(undo.countCategoryIds)))
          .write(BudgetCategoriesTableCompanion(accountCountId: Value(id)));
      await (db.update(db.budgetCategoriesTable)
            ..where((t) => t.id.isIn(undo.useCategoryIds)))
          .write(BudgetCategoriesTableCompanion(accountUseId: Value(id)));
      await (db.update(db.budgetTransactionsTable)
            ..where((t) => t.id.isIn(undo.countTransactionIds)))
          .write(BudgetTransactionsTableCompanion(accountCountId: Value(id)));
      await (db.update(db.budgetTransactionsTable)
            ..where((t) => t.id.isIn(undo.useTransactionIds)))
          .write(BudgetTransactionsTableCompanion(accountUseId: Value(id)));
    });
  }

  // ---- categories -----------------------------------------------------------

  Future<int> _transactionCount(String categoryId) async {
    final row = await db
        .customSelect(
          'SELECT COUNT(*) AS n FROM budget_transactions WHERE category_id = ?',
          variables: [Variable.withString(categoryId)],
        )
        .getSingle();
    return row.read<int>('n');
  }

  Future<bool> _hasChildren(String categoryId) async {
    final row = await db
        .customSelect(
          'SELECT COUNT(*) AS n FROM budget_categories WHERE parent_id = ?',
          variables: [Variable.withString(categoryId)],
        )
        .getSingle();
    return row.read<int>('n') > 0;
  }

  /// Creates or updates a category. Throws [BudgetCycleException] for a parent
  /// or percent loop and [BudgetGroupException] when the chosen parent still
  /// holds transactions of its own (move them first: [moveTransactions]).
  /// A changed counting / interactional account also moves the category's
  /// transactions to it (see [saveCategoryMovingTransactions]).
  Future<String> saveCategory(CategoryInput input) =>
      saveCategoryMovingTransactions(input).then((r) => r.id);

  /// [saveCategory], also saying which transactions followed a changed
  /// account: each one whose stored counting / interactional account differs
  /// from the category's new one gets the new account and, for that side, the
  /// rate [defaultRate] picks for its date. [AccountMoveUndo] restores them.
  Future<({String id, AccountMoveUndo? moved})> saveCategoryMovingTransactions(
    CategoryInput input,
  ) {
    checkNumberOrNull(input.price, 'price');
    checkNumberOrNull(input.percent, 'percent');
    checkNumberOrNull(input.frequencyMonths, 'frequency');
    checkNumberOrNull(input.unitsPerMonth, 'units per month');
    return db.transaction(() async {
      final all = await db.select(db.budgetCategoriesTable).get();
      final id = input.id ?? newId();
      final parentId = input.parentId == id ? null : input.parentId;

      final parentOf = {for (final c in all) c.id: c.parentId};
      if (parentId != null && wouldCreateParentCycle(parentOf, id, parentId)) {
        throw const BudgetCycleException(
          'A category cannot be placed under itself or its own sub-category.',
        );
      }
      final percentOf = {for (final c in all) c.id: c.countPercentOfId};
      final source = input.unit == BudgetUnit.percentPerMonth
          ? input.countPercentOfId
          : null;
      if (source != null && wouldCreatePercentCycle(percentOf, id, source)) {
        throw const BudgetCycleException(
          'These categories would take a percent of each other.',
        );
      }
      if (parentId != null) {
        final parent = all.where((c) => c.id == parentId).firstOrNull;
        final alreadyChild = parent != null && input.id != null
            ? all.any((c) => c.id == input.id && c.parentId == parentId)
            : false;
        if (!alreadyChild && await _transactionCount(parentId) > 0) {
          throw BudgetGroupException(
            parentId,
            'That category has transactions; move them into a sub-category first.',
          );
        }
      }

      final now = dateTimeToDb(DateTime.now())!;
      final end = dateTimeToDb(input.endDate);
      if (input.id == null) {
        await db
            .into(db.budgetCategoriesTable)
            .insert(
              BudgetCategoriesTableCompanion.insert(
                id: id,
                name: requireName(input.name, what: 'category name'),
                isIncome: Value(input.isIncome),
                oneTime: Value(input.oneTime),
                unit: Value(input.unit.db),
                endDate: Value(end),
                price: Value(input.price),
                percent: Value(input.percent),
                frequencyMonths: Value(input.frequencyMonths),
                unitsPerMonth: Value(input.unitsPerMonth),
                parentId: Value(parentId),
                countPercentOfId: Value(source),
                accountCountId: Value(input.accountCountId),
                accountUseId: Value(input.accountUseId),
                createdAt: now,
                updatedAt: now,
              ),
            );
      } else {
        final changed = await (db.update(
          db.budgetCategoriesTable,
        )..where((t) => t.id.equals(id))).write(
          BudgetCategoriesTableCompanion(
            name: Value(requireName(input.name, what: 'category name')),
            isIncome: Value(input.isIncome),
            oneTime: Value(input.oneTime),
            unit: Value(input.unit.db),
            endDate: Value(end),
            price: Value(input.price),
            percent: Value(input.percent),
            frequencyMonths: Value(input.frequencyMonths),
            unitsPerMonth: Value(input.unitsPerMonth),
            parentId: Value(parentId),
            countPercentOfId: Value(source),
            accountCountId: Value(input.accountCountId),
            accountUseId: Value(input.accountUseId),
            updatedAt: Value(now),
          ),
        );
        if (changed == 0) {
          throw const MissingRowException('That category no longer exists.');
        }
      }
      final moved = input.id == null
          ? null
          : await _followCategoryAccounts(
              id,
              accountCountId: input.accountCountId,
              accountUseId: input.accountUseId,
            );
      return (id: id, moved: moved);
    });
  }

  /// Moves the transactions of [categoryId] whose stored accounts differ from
  /// [accountCountId] / [accountUseId] onto them, re-picking the moved side's
  /// rate for each transaction's date. Null when nothing moved.
  Future<AccountMoveUndo?> _followCategoryAccounts(
    String categoryId, {
    required String? accountCountId,
    required String? accountUseId,
  }) async {
    final rows = await (db.select(
      db.budgetTransactionsTable,
    )..where((t) => t.categoryId.equals(categoryId))).get();
    final before = <BudgetTransaction>[];
    for (final row in rows) {
      final countMoved = row.accountCountId != accountCountId;
      final useMoved = row.accountUseId != accountUseId;
      if (!countMoved && !useMoved) continue;
      final at = await _effectiveDate(row.actionId, row.occurredAt);
      before.add(row);
      await (db.update(
        db.budgetTransactionsTable,
      )..where((t) => t.id.equals(row.id))).write(
        BudgetTransactionsTableCompanion(
          accountCountId: countMoved ? Value(accountCountId) : const Value.absent(),
          rateCount: countMoved
              ? Value(await defaultRate(accountCountId, at, excludeTxId: row.id))
              : const Value.absent(),
          accountUseId: useMoved ? Value(accountUseId) : const Value.absent(),
          rateInteract: useMoved
              ? Value(await defaultRate(accountUseId, at, excludeTxId: row.id))
              : const Value.absent(),
          updatedAt: Value(dateTimeToDb(DateTime.now())!),
        ),
      );
    }
    return before.isEmpty ? null : AccountMoveUndo(before);
  }

  /// Puts the moved transactions back exactly as they were (accounts, rates).
  Future<void> undoAccountMove(AccountMoveUndo undo) => db.transaction(() async {
    for (final row in undo.before) {
      await (db.update(
        db.budgetTransactionsTable,
      )..where((t) => t.id.equals(row.id))).write(
        BudgetTransactionsTableCompanion(
          accountCountId: Value(row.accountCountId),
          rateCount: Value(row.rateCount),
          accountUseId: Value(row.accountUseId),
          rateInteract: Value(row.rateInteract),
          updatedAt: Value(dateTimeToDb(DateTime.now())!),
        ),
      );
    }
  });

  /// A transaction's date: its action's start when it has one, else its own.
  Future<DateTime?> _effectiveDate(String? actionId, String? occurredAt) async {
    if (actionId != null) {
      final r = await db
          .customSelect(
            'SELECT start_at FROM actions WHERE id = ?',
            variables: [Variable.withString(actionId)],
          )
          .getSingleOrNull();
      final start = dateTimeFromDb(r?.readNullable<String>('start_at'));
      if (start != null) return start;
    }
    return dateTimeFromDb(occurredAt);
  }

  /// The rate a transaction of account [accountId] dated [at] gets when none
  /// is typed: the rate of the newest transaction of that account (in either
  /// role) dated on an EARLIER day than [at] (app time zone; yesterday or
  /// older, never the same day), else the account's current rate (no earlier
  /// transaction at all). [excludeTxId] = the transaction being written.
  Future<double?> defaultRate(
    String? accountId,
    DateTime? at, {
    String? excludeTxId,
  }) async {
    if (accountId == null) return null;
    final account = await (db.select(
      db.budgetAccountsTable,
    )..where((t) => t.id.equals(accountId))).getSingleOrNull();
    final current = account?.rateToBase;
    if (at == null) return current;
    // Only EARLIER DAYS count (app time zone): same-day siblings (copies,
    // other lines of the same purchase) never set each other's rate.
    final dayStart = dateTimeToDb(localDayStart(at.toUtc()))!;
    const date = 'COALESCE(a.start_at, t.occurred_at)';
    final earlier = await db
        .customSelect(
          'SELECT CASE WHEN t.account_count_id = ?1 AND t.rate_count > 0 '
          'THEN t.rate_count ELSE t.rate_interact END AS r '
          'FROM budget_transactions t '
          'LEFT JOIN actions a ON a.id = t.action_id '
          'WHERE ((t.account_count_id = ?1 AND t.rate_count > 0) OR '
          '(t.account_use_id = ?1 AND t.rate_interact > 0)) AND t.id <> ?2 '
          'AND $date < ?3 '
          'ORDER BY $date DESC, t.created_at DESC LIMIT 1',
          variables: [
            Variable.withString(accountId),
            Variable.withString(excludeTxId ?? ''),
            Variable.withString(dayStart),
          ],
        )
        .getSingleOrNull();
    return earlier?.read<double>('r') ?? current;
  }

  /// A copy of category [id]'s own settings (type, unit, price, percent,
  /// frequency, end date, parent, accounts) named "`name` (copy)", without its
  /// transactions or sub-categories; returns the copy's id, or null when the
  /// category is gone. Undo = [deleteCategory] of the copy.
  Future<String?> duplicateCategory(String id) async {
    final row = await (db.select(
      db.budgetCategoriesTable,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    final copyId = newId();
    final now = dateTimeToDb(DateTime.now())!;
    await db
        .into(db.budgetCategoriesTable)
        .insert(
          row.copyWith(
            id: copyId,
            name: cleanName('${row.name} (copy)', what: 'category name'),
            createdAt: now,
            updatedAt: now,
          ),
        );
    return copyId;
  }

  /// Puts category [id] under [parentId] (null = top level) leaving everything
  /// else as it is. Same checks and exceptions as [saveCategory].
  Future<void> moveCategory(String id, String? parentId) async {
    final c = await (db.select(
      db.budgetCategoriesTable,
    )..where((t) => t.id.equals(id))).getSingle();
    await saveCategory(
      CategoryInput(
        id: c.id,
        name: c.name,
        isIncome: c.isIncome,
        oneTime: c.oneTime,
        unit: BudgetUnit.fromDb(c.unit),
        endDate: dateTimeFromDb(c.endDate),
        price: c.price,
        percent: c.percent,
        frequencyMonths: c.frequencyMonths,
        unitsPerMonth: c.unitsPerMonth,
        parentId: parentId,
        countPercentOfId: c.countPercentOfId,
        accountCountId: c.accountCountId,
        accountUseId: c.accountUseId,
      ),
    );
  }

  /// Drag and drop on the categories board: puts [id] (with everything below
  /// it) under [parentId] (null = top level), in one database transaction.
  /// With [moveParentTransactions] the new parent's own transactions first
  /// move into [id] (it must have no sub-categories: a group holds none);
  /// without it a parent that holds transactions raises
  /// [BudgetGroupException]. Loops raise [BudgetCycleException].
  Future<CategoryMoveUndo> moveCategoryUndoable(
    String id,
    String? parentId, {
    bool moveParentTransactions = false,
  }) {
    return db.transaction(() async {
      final c = await (db.select(
        db.budgetCategoriesTable,
      )..where((t) => t.id.equals(id))).getSingle();
      var moved = const <String>[];
      if (moveParentTransactions && parentId != null) {
        final hasChildren = await (db.select(db.budgetCategoriesTable)
              ..where((t) => t.parentId.equals(id))
              ..limit(1))
            .getSingleOrNull();
        if (hasChildren != null) {
          throw BudgetGroupException(
            id,
            '"${c.name}" has sub-categories, so it cannot take the transactions '
            'of its new parent.',
          );
        }
        moved = [
          for (final t in await (db.select(
            db.budgetTransactionsTable,
          )..where((t) => t.categoryId.equals(parentId))).get())
            t.id,
        ];
        await moveTransactions(parentId, id);
      }
      await moveCategory(id, parentId);
      return CategoryMoveUndo(
        categoryId: id,
        oldParentId: c.parentId,
        newParentId: parentId,
        movedTransactionIds: moved,
      );
    });
  }

  /// Reverts [moveCategoryUndoable]: the old parent back, then the moved
  /// transactions back into the parent they came from.
  Future<void> undoCategoryMove(CategoryMoveUndo u) {
    return db.transaction(() async {
      await moveCategory(u.categoryId, u.oldParentId);
      final from = u.newParentId;
      if (from != null && u.movedTransactionIds.isNotEmpty) {
        await (db.update(
          db.budgetTransactionsTable,
        )..where((t) => t.id.isIn(u.movedTransactionIds))).write(
          BudgetTransactionsTableCompanion(categoryId: Value(from)),
        );
      }
    });
  }

  /// Moves every transaction of [fromCategoryId] into [toCategoryId] (used
  /// when a category with transactions becomes a group). Snapshots stay.
  Future<int> moveTransactions(String fromCategoryId, String toCategoryId) {
    return (db.update(
      db.budgetTransactionsTable,
    )..where((t) => t.categoryId.equals(fromCategoryId))).write(
      BudgetTransactionsTableCompanion(categoryId: Value(toCategoryId)),
    );
  }

  /// Deletes a category: sub-categories become top-level, percent categories
  /// that took a percent of it lose their source, and transactions keep their
  /// amounts with no category. Undo with [undoDeleteCategory].
  Future<CategoryDeleteUndo?> deleteCategory(String id) {
    return db.transaction(() async {
      final category = await (db.select(
        db.budgetCategoriesTable,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (category == null) return null;
      Future<List<String>> ids(String table, String column) async {
        final rows = await db
            .customSelect(
              'SELECT id FROM $table WHERE $column = ?',
              variables: [Variable.withString(id)],
            )
            .get();
        return rows.map((r) => r.read<String>('id')).toList();
      }

      final undo = CategoryDeleteUndo(
        category: category,
        childIds: await ids('budget_categories', 'parent_id'),
        percentDependentIds: await ids(
          'budget_categories',
          'count_percent_of_id',
        ),
        transactionIds: await ids('budget_transactions', 'category_id'),
      );
      await (db.update(db.budgetCategoriesTable)
            ..where((t) => t.parentId.equals(id)))
          .write(const BudgetCategoriesTableCompanion(parentId: Value(null)));
      await (db.update(
        db.budgetCategoriesTable,
      )..where((t) => t.countPercentOfId.equals(id))).write(
        const BudgetCategoriesTableCompanion(countPercentOfId: Value(null)),
      );
      await (db.update(
        db.budgetTransactionsTable,
      )..where((t) => t.categoryId.equals(id))).write(
        const BudgetTransactionsTableCompanion(categoryId: Value(null)),
      );
      await (db.delete(
        db.budgetCategoriesTable,
      )..where((t) => t.id.equals(id))).go();
      return undo;
    });
  }

  Future<void> undoDeleteCategory(CategoryDeleteUndo undo) {
    return db.transaction(() async {
      final back = await (db.select(db.budgetCategoriesTable)
            ..where((t) => t.id.equals(undo.category.id)))
          .getSingleOrNull();
      if (back != null) return; // already restored
      await db.into(db.budgetCategoriesTable).insert(undo.category);
      final id = undo.category.id;
      await (db.update(db.budgetCategoriesTable)
            ..where((t) => t.id.isIn(undo.childIds)))
          .write(BudgetCategoriesTableCompanion(parentId: Value(id)));
      await (db.update(db.budgetCategoriesTable)
            ..where((t) => t.id.isIn(undo.percentDependentIds)))
          .write(BudgetCategoriesTableCompanion(countPercentOfId: Value(id)));
      await (db.update(db.budgetTransactionsTable)
            ..where((t) => t.id.isIn(undo.transactionIds)))
          .write(BudgetTransactionsTableCompanion(categoryId: Value(id)));
    });
  }

  // ---- transactions ---------------------------------------------------------

  /// Creates a transaction, snapshotting the category's income flag, accounts,
  /// price and the accounts' current rates. A rate typed here ([rateCount] /
  /// [rateInteract]) also becomes the account's current rate, unless
  /// [updateAccountRate] is false (AI writes: the rate then belongs to this
  /// transaction only). A given [id] makes the call idempotent: when a row with
  /// that id exists it is returned unchanged.
  Future<String> createTransaction({
    String? id,
    bool updateAccountRate = true,
    required String categoryId,
    String name = '',
    String? actionId,
    DateTime? date,
    double? quantity,
    double? unitPrice,
    double? rateCount,
    double? rateInteract,
  }) {
    final qty = quantity == null
        ? 1.0
        : checkNumber(quantity, 'quantity', nonZero: true);
    final price = checkNumberOrNull(unitPrice, 'price');
    final typedCount = checkNumberOrNull(rateCount, 'exchange rate');
    final typedInteract = checkNumberOrNull(rateInteract, 'exchange rate');
    return db.transaction(() async {
      if (id != null) {
        final existing = await (db.select(
          db.budgetTransactionsTable,
        )..where((t) => t.id.equals(id))).getSingleOrNull();
        if (existing != null) return existing.id;
      }
      final category = await _leafCategory(categoryId);
      final newTxId = id ?? newId();
      final now = DateTime.now();
      final snap = await _snapshot(
        category,
        unitPrice: price,
        typedCount: typedCount,
        typedInteract: typedInteract,
        updateAccountRate: updateAccountRate,
        at: await _effectiveDate(actionId, dateTimeToDb(date ?? now)),
        excludeTxId: newTxId,
      );
      await db
          .into(db.budgetTransactionsTable)
          .insert(
            BudgetTransactionsTableCompanion.insert(
              id: newTxId,
              name: Value(cleanName(name, what: 'transaction name')),
              categoryId: Value(categoryId),
              actionId: Value(actionId),
              occurredAt: dateTimeToDb(date ?? now)!,
              quantity: Value(qty),
              unitPrice: Value(snap.unitPrice),
              isIncome: Value(category.isIncome),
              isAmount: Value(snap.isAmount),
              accountCountId: Value(category.accountCountId),
              accountUseId: Value(category.accountUseId),
              rateCount: Value(snap.rateCount),
              rateInteract: Value(snap.rateInteract),
              createdAt: dateTimeToDb(now)!,
              updatedAt: dateTimeToDb(now)!,
            ),
          );
      return newTxId;
    });
  }

  /// Edits a transaction. Changing the category re-snapshots from the new one.
  Future<void> updateTransaction(
    String id, {
    String? name,
    String? categoryId,
    Value<String?> actionId = const Value.absent(),
    DateTime? date,
    double? quantity,
    double? unitPrice,
    double? rateCount,
    double? rateInteract,
    bool updateAccountRate = true,
    // The user cleared that rate: it is re-picked ([defaultRate]) instead of
    // kept.
    bool resetRateCount = false,
    bool resetRateInteract = false,
  }) {
    final qty = quantity == null
        ? null
        : checkNumber(quantity, 'quantity', nonZero: true);
    unitPrice = checkNumberOrNull(unitPrice, 'price');
    rateCount = checkNumberOrNull(rateCount, 'exchange rate');
    rateInteract = checkNumberOrNull(rateInteract, 'exchange rate');
    return db.transaction(() async {
      final row = await (db.select(
        db.budgetTransactionsTable,
      )..where((t) => t.id.equals(id))).getSingleOrNull();
      if (row == null) {
        throw const MissingRowException('That transaction no longer exists.');
      }
      var companion = BudgetTransactionsTableCompanion(
        name: name == null
            ? const Value.absent()
            : Value(cleanName(name, what: 'transaction name')),
        actionId: actionId,
        occurredAt: date == null
            ? const Value.absent()
            : Value(dateTimeToDb(date)!),
        quantity: qty == null ? const Value.absent() : Value(qty),
        updatedAt: Value(dateTimeToDb(DateTime.now())!),
      );
      final newCategoryId = categoryId ?? row.categoryId;
      final categoryChanged =
          categoryId != null && categoryId != row.categoryId;
      // The category's account may have changed since this row was written:
      // the row follows it (with that side's rate re-picked).
      final category = newCategoryId == null
          ? null
          : await (db.select(
              db.budgetCategoriesTable,
            )..where((t) => t.id.equals(newCategoryId))).getSingleOrNull();
      final countMoved =
          categoryChanged ||
          (category != null && category.accountCountId != row.accountCountId);
      final useMoved =
          categoryChanged ||
          (category != null && category.accountUseId != row.accountUseId);
      if (newCategoryId != null &&
          (countMoved ||
              useMoved ||
              resetRateCount ||
              resetRateInteract ||
              unitPrice != null ||
              rateCount != null ||
              rateInteract != null)) {
        final leaf = await _leafCategory(newCategoryId);
        final snap = await _snapshot(
          leaf,
          unitPrice: unitPrice ?? (categoryChanged ? null : row.unitPrice),
          // Only typed rates move the account; carried-over ones must not.
          typedCount: rateCount,
          typedInteract: rateInteract,
          keepCount: countMoved || resetRateCount ? null : row.rateCount,
          keepInteract: useMoved || resetRateInteract
              ? null
              : row.rateInteract,
          updateAccountRate: updateAccountRate,
          at: await _effectiveDate(
            actionId.present ? actionId.value : row.actionId,
            date == null ? row.occurredAt : dateTimeToDb(date),
          ),
          excludeTxId: id,
        );
        companion = companion.copyWith(
          categoryId: Value(newCategoryId),
          unitPrice: Value(snap.unitPrice),
          isIncome: categoryChanged ? Value(leaf.isIncome) : null,
          isAmount: Value(snap.isAmount),
          accountCountId: countMoved ? Value(leaf.accountCountId) : null,
          accountUseId: useMoved ? Value(leaf.accountUseId) : null,
          rateCount: Value(snap.rateCount),
          rateInteract: Value(snap.rateInteract),
        );
      }
      await (db.update(
        db.budgetTransactionsTable,
      )..where((t) => t.id.equals(id))).write(companion);
    });
  }

  /// Drag and drop in the Transactions list: applies [drop] to transaction
  /// [id] through [updateTransaction] (so a new category re-snapshots its
  /// accounts and rates, a new action gives the date). Returns the row as it
  /// was, for [restoreTransaction]; null when it is gone.
  Future<BudgetTransaction?> dropTransaction(String id, TxDrop drop) async {
    final before = await (db.select(
      db.budgetTransactionsTable,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (before == null) return null;
    final current =
        await _effectiveDate(before.actionId, before.occurredAt) ??
        DateTime.now().toUtc();
    switch (drop.kind) {
      case TxDropKind.action:
        await updateTransaction(id, actionId: Value(drop.actionId));
      case TxDropKind.unlink:
        await updateTransaction(
          id,
          actionId: const Value(null),
          // Keep the date it had (its action's start) unless a day is given.
          date: drop.day == null ? current : atLocalDayOf(current, drop.day!),
        );
      case TxDropKind.day:
        await updateTransaction(id, date: atLocalDayOf(current, drop.day!));
      case TxDropKind.category:
        await updateTransaction(id, categoryId: drop.categoryId);
    }
    return before;
  }

  /// Writes [row] back over the transaction with its id (an UPDATE, never an
  /// insert-or-replace: the row keeps its links). Undo of [dropTransaction].
  Future<void> restoreTransaction(BudgetTransaction row) =>
      db.update(db.budgetTransactionsTable).replace(row);

  Future<BudgetTransaction?> deleteTransaction(String id) async {
    final row = await (db.select(
      db.budgetTransactionsTable,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    await (db.delete(
      db.budgetTransactionsTable,
    )..where((t) => t.id.equals(id))).go();
    return row;
  }

  Future<void> undoDeleteTransaction(BudgetTransaction row) =>
      db.into(db.budgetTransactionsTable).insert(row);

  /// An exact copy of transaction [id] (same name, category, action, date,
  /// quantity and snapshot: price, rates, accounts, income flag) under a new id;
  /// returns that id, or null when the transaction is gone.
  Future<String?> duplicateTransaction(String id) async {
    final row = await (db.select(
      db.budgetTransactionsTable,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    final copyId = newId();
    final now = dateTimeToDb(DateTime.now())!;
    await db
        .into(db.budgetTransactionsTable)
        .insert(row.copyWith(id: copyId, createdAt: now, updatedAt: now));
    return copyId;
  }

  // ---- transaction templates ----------------------------------------------------

  Stream<List<BudgetTxTemplate>> watchTxTemplates() =>
      (db.select(db.budgetTxTemplatesTable)
            ..orderBy([(t) => OrderingTerm.asc(t.name)]))
          .watch()
          .map(
            (rows) =>
                [...rows]..sort((a, b) => compareIgnoringEmoji(a.name, b.name)),
          );

  Future<List<BudgetTxTemplate>> txTemplates() =>
      db.select(db.budgetTxTemplatesTable).get();

  /// Creates (no [id]) or edits a transaction template; returns its id.
  Future<String> saveTxTemplate({
    String? id,
    required String name,
    required String? categoryId,
    double quantity = 1,
    double? unitPrice,
  }) async {
    final now = dateTimeToDb(DateTime.now())!;
    final checked = checkNumber(quantity, 'quantity');
    final qty = checked > 0 ? checked : 1.0;
    unitPrice = checkNumberOrNull(unitPrice, 'price');
    if (id == null) {
      final newTemplateId = newId();
      await db
          .into(db.budgetTxTemplatesTable)
          .insert(
            BudgetTxTemplatesTableCompanion.insert(
              id: newTemplateId,
              name: Value(cleanName(name, what: 'template name')),
              categoryId: Value(categoryId),
              quantity: Value(qty),
              unitPrice: Value(unitPrice),
              createdAt: now,
              updatedAt: now,
            ),
          );
      return newTemplateId;
    }
    await (db.update(db.budgetTxTemplatesTable)..where((t) => t.id.equals(id)))
        .write(
          BudgetTxTemplatesTableCompanion(
            name: Value(cleanName(name, what: 'template name')),
            categoryId: Value(categoryId),
            quantity: Value(qty),
            unitPrice: Value(unitPrice),
            updatedAt: Value(now),
          ),
        );
    return id;
  }

  /// Deletes a template and returns the row for an Undo (null = it was gone).
  Future<BudgetTxTemplate?> deleteTxTemplate(String id) async {
    final row = await (db.select(
      db.budgetTxTemplatesTable,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null) return null;
    await (db.delete(
      db.budgetTxTemplatesTable,
    )..where((t) => t.id.equals(id))).go();
    return row;
  }

  Future<void> undoDeleteTxTemplate(BudgetTxTemplate row) =>
      db.into(db.budgetTxTemplatesTable).insertOnConflictUpdate(row);

  /// A real transaction made from template [templateId]: its category, quantity
  /// and price (null = the category's), named like the template (else like
  /// [fallbackName], e.g. the action), linked to [actionId] and dated [date].
  /// Throws [BudgetGroupException] for a group category and [StateError] when the
  /// template or its category is gone.
  Future<String> createTransactionFromTemplate(
    String templateId, {
    String? actionId,
    DateTime? date,
    String fallbackName = '',
  }) async {
    final t = await (db.select(
      db.budgetTxTemplatesTable,
    )..where((r) => r.id.equals(templateId))).getSingleOrNull();
    if (t == null) throw StateError('That transaction template no longer exists.');
    final categoryId = t.categoryId;
    final exists =
        categoryId != null &&
        await (db.select(
              db.budgetCategoriesTable,
            )..where((c) => c.id.equals(categoryId))).getSingleOrNull() !=
            null;
    if (!exists) {
      throw StateError('The category of "${t.name}" no longer exists.');
    }
    return createTransaction(
      categoryId: categoryId,
      name: t.name.isEmpty ? fallbackName : t.name,
      actionId: actionId,
      date: date,
      quantity: t.quantity,
      unitPrice: t.unitPrice,
    );
  }

  Future<BudgetCategory> _leafCategory(String categoryId) async {
    final category = await (db.select(
      db.budgetCategoriesTable,
    )..where((t) => t.id.equals(categoryId))).getSingle();
    if (await _hasChildren(categoryId)) {
      throw BudgetGroupException(
        categoryId,
        'Pick a category without sub-categories for a transaction.',
      );
    }
    return category;
  }

  /// The price/rates a transaction of [category] stores. Rates typed now
  /// ([typedCount] / [typedInteract]) also become the accounts' current rate;
  /// otherwise a carried-over rate ([keepCount] / [keepInteract]) or the
  /// account's current one is used.
  Future<
    ({double unitPrice, bool isAmount, double? rateCount, double? rateInteract})
  >
  _snapshot(
    BudgetCategory category, {
    double? unitPrice,
    double? typedCount,
    double? typedInteract,
    double? keepCount,
    double? keepInteract,
    bool updateAccountRate = true,
    DateTime? at,
    String? excludeTxId,
  }) async {
    // Read BEFORE a typed rate moves the account's current one.
    final defaultCount = await defaultRate(
      category.accountCountId,
      at,
      excludeTxId: excludeTxId,
    );
    final defaultInteract = await defaultRate(
      category.accountUseId,
      at,
      excludeTxId: excludeTxId,
    );

    Future<void> setAccountRate(String? accountId, double? typed) async {
      if (accountId == null || typed == null || !(typed > 0)) return;
      await (db.update(
        db.budgetAccountsTable,
      )..where((t) => t.id.equals(accountId))).write(
        BudgetAccountsTableCompanion(
          rateToBase: Value(typed),
          updatedAt: Value(dateTimeToDb(DateTime.now())!),
        ),
      );
    }

    bool ok(double? v) => v != null && v > 0;
    if (updateAccountRate) {
      await setAccountRate(category.accountCountId, typedCount);
      await setAccountRate(category.accountUseId, typedInteract);
    }

    final isAmount = category.unit == BudgetUnit.percentPerMonth.db;
    return (
      unitPrice: isAmount ? 0.0 : (unitPrice ?? category.price ?? 0),
      isAmount: isAmount,
      rateCount: ok(typedCount)
          ? typedCount
          : ok(keepCount)
          ? keepCount
          : defaultCount,
      rateInteract: ok(typedInteract)
          ? typedInteract
          : ok(keepInteract)
          ? keepInteract
          : defaultInteract,
    );
  }

  /// Quantity of the newest transaction of [categoryId] (prefill for quick
  /// add), or null when it has none.
  Future<double?> lastQuantity(String categoryId) async {
    final row = await db
        .customSelect(
          'SELECT quantity FROM budget_transactions WHERE category_id = ? '
          'ORDER BY created_at DESC LIMIT 1',
          variables: [Variable.withString(categoryId)],
        )
        .getSingleOrNull();
    return row?.read<double>('quantity');
  }

  /// Guess for quick add, from the schedule alone: the timed action running
  /// now (`start <= now < end`) that started most recently, else the one that
  /// ended most recently, else null.
  Future<String?> suggestedActionId({DateTime? nowUtc}) async {
    final now = dateTimeToDb(nowUtc ?? DateTime.now().toUtc())!;
    final running = await db
        .customSelect(
          'SELECT a.id AS id FROM actions a '
          'WHERE a.is_all_day = 0 AND a.start_at IS NOT NULL '
          'AND a.end_at IS NOT NULL AND a.start_at <= ? AND a.end_at > ? '
          'ORDER BY a.start_at DESC LIMIT 1',
          variables: [Variable.withString(now), Variable.withString(now)],
        )
        .getSingleOrNull();
    if (running != null) return running.read<String>('id');
    final finished = await db
        .customSelect(
          'SELECT a.id AS id FROM actions a '
          'WHERE a.is_all_day = 0 AND a.end_at IS NOT NULL AND a.end_at <= ? '
          'ORDER BY a.end_at DESC LIMIT 1',
          variables: [Variable.withString(now)],
        )
        .getSingleOrNull();
    return finished?.read<String>('id');
  }
}
