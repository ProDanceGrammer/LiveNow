import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path_provider/path_provider.dart';

import '../domain/notes_plain_text.dart';
import 'accounts/profile_paths.dart';
import 'people_seed.dart';
import 'sync/sync_schema.dart';
import 'tables.dart';

part 'database.g.dart';

@DriftDatabase(
  tables: [
    ActionsTable,
    ActionDependenciesTable,
    ActionOccurrencesTable,
    MetricsTable,
    ActionMetricsTable,
    ActionTemplatesTable,
    CountableActivitiesTable,
    MetricDependenciesTable,
    BudgetAccountsTable,
    BudgetCategoriesTable,
    BudgetTransactionsTable,
    BudgetSettingsTable,
    SavedViewsTable,
    PlanItemsTable,
    PlanOverridesTable,
    BudgetTxTemplatesTable,
    PlanCollectionsTable,
    FormsTable,
    CalendarZonesTable,
    AiThreadsTable,
    AiMessagesTable,
    AiJobsTable,
    AiBatchesTable,
    AiBatchItemsTable,
    AiBlobsTable,
    ProductAliasesTable,
    AiRulesMemoryTable,
    AiSettingsTable,
    PeopleClosenessTable,
    PeopleFrequenciesTable,
    PeopleTable,
    AppSettingsTable,
  ],
)
class AppDatabase extends _$AppDatabase {
  /// The database of the signed-in account ([activeProfileDirectory], captured
  /// NOW, so a later account switch cannot redirect an already created
  /// instance), else the app-support folder / `LIVENOW_DATA_DIR` / the hub's.
  AppDatabase() : super(_openConnection(activeProfileDirectory));

  /// The database file of one account's profile folder.
  AppDatabase.inDirectory(Directory directory)
    : super(_openConnection(directory));

  /// Lets tests inject an in-memory executor instead of the real file.
  AppDatabase.forTesting(super.executor);

  @override
  int get schemaVersion => 22;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await seedPeopleLists(this);
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        // Continue-with-same-action: sequence numbers + countable activities.
        await m.createTable(countableActivitiesTable);
        await m.addColumn(actionsTable, actionsTable.sequenceNumber);
        await m.addColumn(actionsTable, actionsTable.countableActivityId);
      }
      if (from < 3) {
        // Metrics become growth directions: new columns (all defaulted, so
        // old rows become non-main boolean directions), the old `leading` /
        // `target_interval_days` columns are dropped, and directions get a
        // dependency graph. alterTable rebuilds the table with foreign keys
        // switched off by drift, so action_metrics links survive.
        await m.createTable(metricDependenciesTable);
        await m.alterTable(
          TableMigration(
            metricsTable,
            newColumns: [
              metricsTable.kind,
              metricsTable.timeWindow,
              metricsTable.target,
              metricsTable.isMain,
              metricsTable.importanceLevel,
              metricsTable.icon,
              metricsTable.posX,
              metricsTable.posY,
            ],
          ),
        );
      }
      if (from < 4) {
        // Rich-text notes (editor Document JSON) on every action.
        await m.addColumn(actionsTable, actionsTable.notes);
      }
      if (from >= 3 && from < 5) {
        // An emoji icon on growth directions (older databases already got it
        // with the v3 table rebuild above).
        await m.addColumn(metricsTable, metricsTable.icon);
      }
      if (from >= 3 && from < 6) {
        // Mindmap node positions (same: the v3 rebuild covers older ones).
        await m.addColumn(metricsTable, metricsTable.posX);
        await m.addColumn(metricsTable, metricsTable.posY);
      }
      if (from < 7) {
        // Calendar range filter and the Current board's ORDER BY start_at.
        await m.createIndex(idxActionsStart);
      }
      if (from < 8) {
        // Drops actions.priority. A plain DROP COLUMN fails because of its
        // CHECK constraint, so the table is rebuilt (indexes are recreated by
        // drift; foreign keys are off during the rebuild so links survive).
        // notes_text is new to the rebuilt table when coming from < 9 (it is
        // listed so the copy does not look for it in the old table).
        await m.alterTable(
          TableMigration(
            actionsTable,
            // plan_item_id / plan_key (v14) are new to the rebuilt table too.
            newColumns: [
              if (from < 9) actionsTable.notesText,
              actionsTable.planItemId,
              actionsTable.planKey,
              actionsTable.notifications,
              actionsTable.notificationsOff,
            ],
          ),
        );
      }
      if (from >= 8 && from < 9) {
        await m.addColumn(actionsTable, actionsTable.notesText);
      }
      if (from < 9) {
        await backfillNotesText();
      }
      if (from < 10) {
        // Budget: accounts, categories, transactions (linked to actions) and
        // a small settings store. Purely additive.
        await m.createTable(budgetAccountsTable);
        await m.createTable(budgetCategoriesTable);
        await m.createTable(budgetTransactionsTable);
        await m.createTable(budgetSettingsTable);
        await m.createIndex(idxBudgetCategoriesParent);
        await m.createIndex(idxBudgetTxCategory);
        await m.createIndex(idxBudgetTxAction);
      }
      if (from < 11) {
        // Sync bookkeeping: every existing row gets a version (seeded from its
        // updated_at); the triggers are (re)created by beforeOpen below.
        await createSyncTables(this);
        await backfillSyncVersions(this);
      }
      if (from >= 10 && from < 12) {
        // Account pictures. (From < 10 the budget table was just created with
        // the column already.)
        // Only when it is really missing, so a half-migrated or hand-built
        // file cannot fail with "duplicate column".
        final columns = await customSelect(
          'PRAGMA table_info(budget_accounts)',
        ).get();
        if (!columns.any((r) => r.read<String>('name') == 'icon')) {
          await m.addColumn(budgetAccountsTable, budgetAccountsTable.icon);
        }
      }
      if (from < 13) {
        // Saved sort / filter views (purely additive).
        await m.createTable(savedViewsTable);
      }
      if (from < 16) {
        // Plan collections: a table and the membership column on plan_items (an
        // older plan_items table already got the column when it was created).
        await m.createTable(planCollectionsTable);
        final cols = await customSelect('PRAGMA table_info(plan_items)').get();
        // (No plan_items yet = a database older than v14: the from < 14 step
        // below creates it WITH the column.)
        if (cols.isNotEmpty &&
            !cols.any((r) => r.read<String>('name') == 'collections')) {
          await m.addColumn(planItemsTable, planItemsTable.collections);
        }
      }
      if (from < 15) {
        // Transaction templates (purely additive).
        await m.createTable(budgetTxTemplatesTable);
      }
      if (from < 17) {
        // Forms (purely additive).
        await m.createTable(formsTable);
      }
      if (from < 18) {
        // Extra calendar timezones (purely additive).
        await m.createTable(calendarZonesTable);
      }
      if (from < 19) {
        // The AI assistant's chat, job queue and learned rules (purely
        // additive; ai_settings is device-local).
        await m.createTable(aiThreadsTable);
        await m.createTable(aiMessagesTable);
        await m.createTable(aiJobsTable);
        await m.createTable(aiBatchesTable);
        await m.createTable(aiBatchItemsTable);
        await m.createTable(aiBlobsTable);
        await m.createTable(productAliasesTable);
        await m.createTable(aiRulesMemoryTable);
        await m.createTable(aiSettingsTable);
      }
      if (from < 20) {
        // Per-action notifications and mute (a v8 rebuild above already
        // created them, hence the check).
        final cols = await customSelect('PRAGMA table_info(actions)').get();
        final names = {for (final r in cols) r.read<String>('name')};
        if (!names.contains('notifications')) {
          await m.addColumn(actionsTable, actionsTable.notifications);
        }
        if (!names.contains('notifications_off')) {
          await m.addColumn(actionsTable, actionsTable.notificationsOff);
        }
      }
      if (from < 21) {
        // People: closeness levels, "Contact every" choices, people and the
        // synced settings table, plus the starter lists (only here, so a list
        // the user deleted later stays deleted).
        await m.createTable(peopleClosenessTable);
        await m.createTable(peopleFrequenciesTable);
        await m.createTable(peopleTable);
        await m.createTable(appSettingsTable);
        await seedPeopleLists(this);
      }
      if (from < 22) {
        // Directions get 3 / 6 / 9-month periods: the time_window CHECK
        // changes, so `metrics` is rebuilt (foreign keys are off during the
        // rebuild, links survive). No newColumns: every column already exists
        // in the old table here (an older step's rebuild/addColumn ran first).
        await m.alterTable(TableMigration(metricsTable));
      }
      if (from < 14) {
        // Planning: plan items, their per-day overrides, and the link from a
        // generated action back to its plan. (A database older than v8 got the
        // two action columns with the v8 rebuild above.)
        await m.createTable(planItemsTable);
        await m.createTable(planOverridesTable);
        final cols = await customSelect('PRAGMA table_info(actions)').get();
        final names = {for (final r in cols) r.read<String>('name')};
        if (!names.contains('plan_item_id')) {
          await m.addColumn(actionsTable, actionsTable.planItemId);
        }
        if (!names.contains('plan_key')) {
          await m.addColumn(actionsTable, actionsTable.planKey);
        }
        // (IF NOT EXISTS: the v8 rebuild above already recreates every index
        // the table declares.)
        await customStatement(
          'CREATE INDEX IF NOT EXISTS idx_actions_plan '
          'ON actions (plan_item_id, plan_key)',
        );
      }
    },
    // Runs after onCreate/onUpgrade on EVERY open: a TableMigration rebuild
    // drops a table's triggers, so they are recreated each time, and rows
    // written without them get a version.
    beforeOpen: (details) async {
      await ensureSyncTriggers(this);
      // The People starter lists are identical on every device: stamp them
      // alike (not as this device's edits) before the generic reconcile.
      await backfillSeedVersions(this, kPeopleSeededTables);
      await reconcileSyncVersions(this);
    },
  );

  /// Derives `notes_text` from every existing `notes` value (schema v9's
  /// one-off, and again after a backup import), in id-ordered batches so memory stays flat with thousands of rows.
  Future<void> backfillNotesText() async {
    const batchSize = 200;
    var lastId = '';
    while (true) {
      final rows = await customSelect(
        'SELECT id, notes FROM actions '
        'WHERE notes IS NOT NULL AND id > ? ORDER BY id LIMIT $batchSize',
        variables: [Variable.withString(lastId)],
      ).get();
      if (rows.isEmpty) return;
      for (final r in rows) {
        final id = r.read<String>('id');
        lastId = id;
        final text = notesPlainText(r.read<String>('notes'));
        if (text == null) continue;
        await customStatement(
          'UPDATE actions SET notes_text = ? WHERE id = ?',
          [text, id],
        );
      }
    }
  }
}

/// Where the database file lives: the app-support folder, or — for automated
/// UI runs that must never touch the real data — the folder named by the
/// `LIVENOW_DATA_DIR` environment variable.
Future<Directory> _databaseDirectory() async {
  final override = Platform.environment['LIVENOW_DATA_DIR'];
  if (override != null && override.isNotEmpty) {
    return Directory(override).create(recursive: true);
  }
  final hub = databaseDirectoryOverride;
  if (hub != null) return hub.create(recursive: true);
  return getApplicationSupportDirectory();
}

/// Set by the sync hub (`--hub`) before it opens its database: the hub keeps
/// its OWN folder next to the app's, never the desktop app's data.
/// `LIVENOW_DATA_DIR` still wins over it.
Directory? databaseDirectoryOverride;

DatabaseConnection _openConnection(Directory? profile) {
  return driftDatabase(
    name: 'livenow',
    native: DriftNativeOptions(
      databaseDirectory: profile == null
          ? _databaseDirectory
          : () => profile.create(recursive: true),
      setup: (db) {
        db.execute('PRAGMA foreign_keys = ON;');
        db.execute('PRAGMA journal_mode = WAL;');
        // A second connection (hub admin, backup copy) waits for a lock
        // instead of failing at once with SQLITE_BUSY.
        db.execute('PRAGMA busy_timeout = 5000;');
      },
    ),
  );
}
