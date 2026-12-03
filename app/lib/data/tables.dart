import 'package:drift/drift.dart';

/// One action.
///
/// The Dart class is named `ActionsTable` (not `Actions`) because
/// `package:flutter/widgets.dart` already exports a widget called `Actions`;
/// reusing that name would collide wherever both packages are imported.
///
/// `done` is a plain manual flag (Start clears it, Finish sets it) — it is
/// NOT the same as "is this done for filtering/board purposes". That's a
/// derived value, `domain/done_rule.dart`'s `isDoneBefore()`: for a
/// scheduled, non-all-day action it's computed live from `endAt` vs. now
/// (so Postpone moving the schedule is what flips it, not this flag); for an
/// unscheduled or all-day action it just mirrors this flag.
@DataClassName('ActionRow')
@TableIndex(name: 'idx_actions_done_start', columns: {#done, #startAt})
@TableIndex(name: 'idx_actions_allday_start', columns: {#isAllDay, #startAt})
@TableIndex(name: 'idx_actions_start', columns: {#startAt})
@TableIndex(name: 'idx_actions_plan', columns: {#planItemId, #planKey})
class ActionsTable extends Table {
  @override
  String get tableName => 'actions';

  TextColumn get id => text()();
  TextColumn get name => text()();
  BoolColumn get done => boolean().withDefault(const Constant(false))();
  TextColumn get postponeFlex =>
      text().withDefault(const Constant('flexible'))();
  TextColumn get depthLevel => text().nullable()();

  /// UTC ISO-8601 text, chosen over Drift's native DateTime column so the
  /// on-disk representation matches what a future Postgres sync target
  /// expects, rather than sqlite's integer default.
  TextColumn get startAt => text().nullable()();
  TextColumn get endAt => text().nullable()();
  BoolColumn get isAllDay => boolean().withDefault(const Constant(false))();
  IntColumn get estimatedMinutes => integer().nullable()();
  TextColumn get resultNote => text().nullable()();

  /// The action's rich-text description (checklists, bullets, headings…):
  /// the editor's Document JSON, or null when empty. Written by the notes
  /// editor in the action dialog; `result_note` stays a separate, unused
  /// plain "outcome" field.
  TextColumn get notes => text().nullable()();

  /// Lower-cased plain text of [notes], derived (see `notesPlainText`) and
  /// written next to it; only used by the All list's notes search.
  TextColumn get notesText => text().nullable()();
  TextColumn get completedAt => text().nullable()();

  /// Position in a "Continue with Same Action" chain (`[#2] Read a Bible`).
  /// The name prefix is display only; this column is the source of truth.
  IntColumn get sequenceNumber => integer().nullable()();

  /// The repeatable activity type this action is an instance of; its past
  /// durations feed the predicted duration of a continuation.
  TextColumn get countableActivityId => text().nullable().references(
    CountableActivitiesTable,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// The plan item this action was generated from (schema v14; null = made by
  /// hand) and the occurrence it was (`YYYY-MM-DD#index`). A soft reference
  /// (the plan item may be deleted later); it makes a re-confirmation
  /// idempotent and lets "remove future actions" find what a plan made.
  TextColumn get planItemId => text().nullable()();
  TextColumn get planKey => text().nullable()();

  /// Extra notifications of this action (schema v20): JSON
  /// `[{"n":5,"u":"minutes"},...]`, each firing that long before the start
  /// (an all-day action counts from 00:00 of its day); null = none. See
  /// `domain/notification_rules.dart`.
  TextColumn get notifications => text().nullable()();

  /// The action's bell is muted (schema v20): it gets no notification at all.
  BoolColumn get notificationsOff =>
      boolean().withDefault(const Constant(false))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<String> get customConstraints => [
    "CHECK (postpone_flex IN ('flexible','hard','impossible'))",
    "CHECK (depth_level IS NULL OR depth_level IN ('easy','medium','deep'))",
  ];
}

/// A trackable, repeatable activity type (e.g. "Read the Bible"). Actions
/// link to one so the average of its recent finished runs can predict how
/// long the next one takes.
@DataClassName('CountableActivity')
class CountableActivitiesTable extends Table {
  @override
  String get tableName => 'countable_activities';

  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A "this must follow that" edge between two actions. This is the core
/// GTD dependency chain (previous/next actions); there is no parent/child
/// hierarchy in this schema.
@DataClassName('ActionDependency')
@TableIndex(name: 'idx_dep_successor', columns: {#successorId})
class ActionDependenciesTable extends Table {
  @override
  String get tableName => 'action_dependencies';

  TextColumn get id => text()();
  @ReferenceName('predecessorDependencies')
  TextColumn get predecessorId =>
      text().references(ActionsTable, #id, onDelete: KeyAction.cascade)();
  @ReferenceName('successorDependencies')
  TextColumn get successorId =>
      text().references(ActionsTable, #id, onDelete: KeyAction.cascade)();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<String> get customConstraints => [
    'UNIQUE (predecessor_id, successor_id)',
    'CHECK (predecessor_id <> successor_id)',
  ];
}

/// Append-only log of started/finished/postponed occurrences for an action.
/// Used both for time tracking (Start/Finish/Continue buttons) and to derive
/// recurring-action history for the metric balance calculation, since
/// postpone just moves `start_at`/`end_at` on the same action row.
@DataClassName('ActionOccurrence')
@TableIndex(name: 'idx_occurrence_action', columns: {#actionId})
class ActionOccurrencesTable extends Table {
  @override
  String get tableName => 'action_occurrences';

  TextColumn get id => text()();
  TextColumn get actionId =>
      text().references(ActionsTable, #id, onDelete: KeyAction.cascade)();
  TextColumn get startedAt => text().nullable()();
  TextColumn get finishedAt => text().nullable()();
  TextColumn get outcome => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<String> get customConstraints => [
    "CHECK (outcome IS NULL OR outcome IN ('done','skipped','postponed'))",
  ];
}

/// A growth direction ("metric"): a personal consistent goal such as "I sleep
/// enough". Actions increment it (see `action_metrics`); its progress, weight
/// and urgency are computed by `domain/growth_rules.dart`.
///
/// - `kind`: `boolean` (progress is derived from linked actions or from the
///   directions it depends on), `count` (each finished action counts 1) or
///   `hours` (finished actions count their duration).
/// - `time_window`: how far back finished actions count (`week`, `month`,
///   `three_months`, `half_year`, `nine_months`, `year`, `five_years`); null for boolean directions. Named `time_window`
///   because `window` is a reserved SQL word.
/// - `target`: the amount that means 100% progress for count/hours.
/// - `is_main`: a main growth direction, always weighing 1000.
/// - `icon`: an emoji shown before the name (null = none).
/// - `pos_x`/`pos_y`: the node's position on the Mindmap (null = auto layout).
/// - `weight` and `importance_level` are derived caches, rewritten by
///   `MetricService.recomputeWeights()` whenever the graph or a main flag
///   changes (so SQL can read them without re-walking the graph).
@DataClassName('Metric')
class MetricsTable extends Table {
  @override
  String get tableName => 'metrics';

  TextColumn get id => text()();
  TextColumn get name => text()();
  RealColumn get weight => real().withDefault(const Constant(0))();
  TextColumn get kind => text().withDefault(const Constant('boolean'))();
  TextColumn get timeWindow => text().nullable()();
  RealColumn get target => real().withDefault(const Constant(1))();
  BoolColumn get isMain => boolean().withDefault(const Constant(false))();
  IntColumn get importanceLevel => integer().withDefault(const Constant(0))();
  TextColumn get icon => text().nullable()();

  /// Where the node sits on the Mindmap canvas (null = not placed yet).
  RealColumn get posX => real().nullable()();
  RealColumn get posY => real().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<String> get customConstraints => [
    "CHECK (kind IN ('boolean','count','hours'))",
    "CHECK (time_window IS NULL OR time_window IN "
        "('week','month','three_months','half_year','nine_months',"
        "'year','five_years'))",
    "CHECK (kind = 'boolean' OR time_window IS NOT NULL)",
  ];
}

/// "[metric_id] depends on [depends_on_id]" — equivalently, depends_on_id
/// *leads to* metric_id (it is a sub-direction of it). A graph, not a tree:
/// a direction can lead to several others. Kept acyclic by `MetricService`.
@DataClassName('MetricDependency')
@TableIndex(name: 'idx_metric_dep_depends_on', columns: {#dependsOnId})
class MetricDependenciesTable extends Table {
  @override
  String get tableName => 'metric_dependencies';

  TextColumn get id => text()();
  @ReferenceName('dependentMetricLinks')
  TextColumn get metricId =>
      text().references(MetricsTable, #id, onDelete: KeyAction.cascade)();
  @ReferenceName('contributingMetricLinks')
  TextColumn get dependsOnId =>
      text().references(MetricsTable, #id, onDelete: KeyAction.cascade)();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<String> get customConstraints => [
    'UNIQUE (metric_id, depends_on_id)',
    'CHECK (metric_id <> depends_on_id)',
  ];
}

/// Join table: which metrics an action increments.
@DataClassName('ActionMetric')
@TableIndex(name: 'idx_action_metrics_metric', columns: {#metricId})
class ActionMetricsTable extends Table {
  @override
  String get tableName => 'action_metrics';

  TextColumn get id => text()();
  TextColumn get actionId =>
      text().references(ActionsTable, #id, onDelete: KeyAction.cascade)();
  TextColumn get metricId =>
      text().references(MetricsTable, #id, onDelete: KeyAction.cascade)();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<String> get customConstraints => ['UNIQUE (action_id, metric_id)'];
}

/// A saved "new from template" preset. `payload` is a JSON blob holding the
/// default action fields plus linked metric ids.
@DataClassName('ActionTemplate')
class ActionTemplatesTable extends Table {
  @override
  String get tableName => 'action_templates';

  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get payload => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A named sort / filter preset of one screen (schema v13). `kind` says what it
/// stores (`sort`, `filter` or `both`), `payload` is JSON `{"sort": {...},
/// "filter": {...}}` written by `domain/saved_views.dart`; at most one view per
/// screen is the default (`is_default`). Synced like every other table, so the
/// ids a filter mentions exist on every device.
@DataClassName('SavedView')
class SavedViewsTable extends Table {
  @override
  String get tableName => 'saved_views';

  TextColumn get id => text()();
  TextColumn get screen => text()();
  TextColumn get name => text()();
  TextColumn get kind => text().withDefault(const Constant('both'))();
  TextColumn get payload => text().withDefault(const Constant('{}'))();
  BoolColumn get isDefault => boolean().withDefault(const Constant(false))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A form (schema v17): a questionnaire the owner fills for a set of selected
/// actions; every ticked answer adds growth directions (and optionally a
/// Countable Activity) to them. `payload` is the JSON of `domain/forms.dart`
/// (questions, options, the directions behind each option); directions and
/// activities are referenced by id / name inside it, never by foreign key, so a
/// deleted direction cannot break a synced form. Synced like every other table.
@DataClassName('FormRow')
class FormsTable extends Table {
  @override
  String get tableName => 'forms';

  TextColumn get id => text()();
  TextColumn get name => text().withDefault(const Constant(''))();
  TextColumn get payload => text().withDefault(const Constant('{}'))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// An extra timezone shown as an hour column beside the calendar's own (schema
/// v18). `tz` is an IANA name; `label` is what the column header says (editable,
/// starts as flag + city). Synced, so a phone shows the same columns.
@DataClassName('CalendarZone')
class CalendarZonesTable extends Table {
  @override
  String get tableName => 'calendar_zones';

  TextColumn get id => text()();
  TextColumn get tz => text()();
  TextColumn get label => text().withDefault(const Constant(''))();
  IntColumn get position => integer().withDefault(const Constant(0))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A reusable transaction (schema v15): what a plan item creates next to the
/// actions it generates, and what the Budget > Transactions screen lists as
/// "templates". `category_id` is a soft reference (the category may be deleted;
/// creating a transaction from such a template is then refused), `unit_price`
/// null = the category's own price.
@DataClassName('BudgetTxTemplate')
class BudgetTxTemplatesTable extends Table {
  @override
  String get tableName => 'budget_tx_templates';

  TextColumn get id => text()();
  TextColumn get name => text().withDefault(const Constant(''))();
  TextColumn get categoryId => text().nullable()();
  RealColumn get quantity => real().withDefault(const Constant(1))();
  RealColumn get unitPrice => real().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A recurring plan (schema v14): what the calendar's planning mode shows as
/// translucent blocks and what "confirm" turns into real actions.
/// `kind` is `cycle` (every N days, occurrences per cycle day) or `monthly`;
/// `rule` is the JSON of `domain/plan_rules.dart` (`CycleRule` / `MonthlyRule`);
/// `start_date` / `end_date` are Istanbul local dates `YYYY-MM-DD`; `forever`
/// keeps a rolling window of real actions topped up; `template_id` is a soft
/// reference to the template it was made from.
@DataClassName('PlanItem')
class PlanItemsTable extends Table {
  @override
  String get tableName => 'plan_items';

  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get templateId => text().nullable()();
  TextColumn get kind => text().withDefault(const Constant('cycle'))();
  TextColumn get startDate => text()();
  TextColumn get endDate => text().nullable()();
  BoolColumn get forever => boolean().withDefault(const Constant(false))();
  BoolColumn get paused => boolean().withDefault(const Constant(false))();
  TextColumn get rule => text().withDefault(const Constant('{}'))();

  /// JSON list of the ids of the plan collections this item belongs to (schema
  /// v16; null = none). Ids of deleted collections are ignored when read.
  TextColumn get collections => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A named group of plan items (schema v16), e.g. "Sport"; `visible` says
/// whether planning mode draws its items' ghost blocks (synced, so every device
/// agrees). Hiding changes nothing else.
@DataClassName('PlanCollection')
class PlanCollectionsTable extends Table {
  @override
  String get tableName => 'plan_collections';

  TextColumn get id => text()();
  TextColumn get name => text()();
  BoolColumn get visible => boolean().withDefault(const Constant(true))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// "This day only" edit of one occurrence of a plan item (or its removal). The
/// id is `<planItemId>|<date>|<index>`, so two devices editing the same
/// occurrence merge as one row.
@DataClassName('PlanOverride')
@TableIndex(name: 'idx_plan_overrides_item', columns: {#planItemId})
class PlanOverridesTable extends Table {
  @override
  String get tableName => 'plan_overrides';

  TextColumn get id => text()();
  TextColumn get planItemId =>
      text().references(PlanItemsTable, #id, onDelete: KeyAction.cascade)();
  TextColumn get date => text()();
  IntColumn get occurrenceIndex => integer().withDefault(const Constant(0))();
  IntColumn get startMin => integer().nullable()();
  IntColumn get durationMin => integer().nullable()();
  TextColumn get name => text().nullable()();
  BoolColumn get skipped => boolean().withDefault(const Constant(false))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

// ---- Budget (schema v10) -----------------------------------------------------
// Money is stored as plain REAL and rounded by `domain/budget_rules.dart`
// (like `metrics.target`). A transaction snapshots its own price, rates, income
// flag and accounts so editing a category never rewrites history or balances.

/// A place money lives: its own currency and its current rate to the base
/// currency (units of this currency per 1 base unit — the spec's "Euro Rate").
@DataClassName('BudgetAccount')
class BudgetAccountsTable extends Table {
  @override
  String get tableName => 'budget_accounts';

  TextColumn get id => text()();
  TextColumn get name => text()();

  /// Free label: electronic money / cash / crypto. Optional, for readability.
  TextColumn get type => text().nullable()();
  TextColumn get currency => text()();
  RealColumn get rateToBase => real().withDefault(const Constant(1))();
  RealColumn get openingBalance => real().withDefault(const Constant(0))();

  /// The account's picture: a square PNG (96 px) as base64 text, or null (the
  /// purse icon is shown instead). Text rather than a BLOB so the sync log and
  /// the JSON backup carry it like any other column.
  TextColumn get icon => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<String> get customConstraints => ['CHECK (rate_to_base > 0)'];
}

/// A budget category. A "group" is simply a category that has children; only
/// leaves carry prices/units/transactions. NULL replaces the Notion `-1`
/// sentinels everywhere.
@DataClassName('BudgetCategory')
@TableIndex(name: 'idx_budget_categories_parent', columns: {#parentId})
class BudgetCategoriesTable extends Table {
  @override
  String get tableName => 'budget_categories';

  TextColumn get id => text()();
  TextColumn get name => text()();
  BoolColumn get isIncome => boolean().withDefault(const Constant(false))();
  BoolColumn get oneTime => boolean().withDefault(const Constant(false))();

  /// piece | kilogram | month | percent_per_month
  TextColumn get unit => text().withDefault(const Constant('month'))();

  /// UTC ISO-8601 text; the category stops counting after it.
  TextColumn get endDate => text().nullable()();
  RealColumn get price => real().nullable()();
  RealColumn get percent => real().nullable()();
  RealColumn get frequencyMonths => real().nullable()();
  RealColumn get unitsPerMonth => real().nullable()();

  @ReferenceName('childCategories')
  TextColumn get parentId => text().nullable().references(
    BudgetCategoriesTable,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// For `percent_per_month`: the (leaf) category the percentage is taken of.
  @ReferenceName('percentDistributors')
  TextColumn get countPercentOfId => text().nullable().references(
    BudgetCategoriesTable,
    #id,
    onDelete: KeyAction.setNull,
  )();

  /// Account whose currency the category is COUNTED in / that money actually
  /// moves through ("Account to count" / "Account to use" in the spec).
  @ReferenceName('countedCategories')
  TextColumn get accountCountId => text().nullable().references(
    BudgetAccountsTable,
    #id,
    onDelete: KeyAction.setNull,
  )();
  @ReferenceName('usedCategories')
  TextColumn get accountUseId => text().nullable().references(
    BudgetAccountsTable,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<String> get customConstraints => [
    "CHECK (unit IN ('piece','kilogram','month','percent_per_month'))",
    'CHECK (parent_id IS NULL OR parent_id <> id)',
  ];
}

/// One income/expense record. The date follows the linked action's start live
/// (`COALESCE(actions.start_at, occurred_at)`); `occurred_at` is the fallback
/// and the frozen date once the action is gone.
@DataClassName('BudgetTransaction')
@TableIndex(name: 'idx_budget_tx_category', columns: {#categoryId})
@TableIndex(name: 'idx_budget_tx_action', columns: {#actionId})
class BudgetTransactionsTable extends Table {
  @override
  String get tableName => 'budget_transactions';

  TextColumn get id => text()();
  TextColumn get name => text().withDefault(const Constant(''))();
  TextColumn get categoryId => text().nullable().references(
    BudgetCategoriesTable,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get actionId => text().nullable().references(
    ActionsTable,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get occurredAt => text()();
  RealColumn get quantity => real().withDefault(const Constant(1))();

  /// Price per unit actually used (snapshot of the category price).
  RealColumn get unitPrice => real().withDefault(const Constant(0))();
  BoolColumn get isIncome => boolean().withDefault(const Constant(false))();

  /// True for percent categories: `quantity` already IS the amount.
  BoolColumn get isAmount => boolean().withDefault(const Constant(false))();
  @ReferenceName('countedTransactions')
  TextColumn get accountCountId => text().nullable().references(
    BudgetAccountsTable,
    #id,
    onDelete: KeyAction.setNull,
  )();
  @ReferenceName('usedTransactions')
  TextColumn get accountUseId => text().nullable().references(
    BudgetAccountsTable,
    #id,
    onDelete: KeyAction.setNull,
  )();
  RealColumn get rateCount => real().nullable()();
  RealColumn get rateInteract => real().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Small key/value store: base_currency, period_months, tolerance.
@DataClassName('BudgetSetting')
class BudgetSettingsTable extends Table {
  @override
  String get tableName => 'budget_settings';

  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

// ---- AI assistant (schema v19) -------------------------------------------
//
// The chat and its work queue. All of these are synced EXCEPT `ai_settings`:
// the phone writes a message + a job (+ a photo) locally, sync carries them to
// the hub, the hub's worker does the job and writes the replies / results back
// as ordinary rows. No foreign keys: a merge must never be blocked or cascaded
// by one, and every reference is checked in code.

/// One conversation.
@DataClassName('AiThread')
class AiThreadsTable extends Table {
  @override
  String get tableName => 'ai_threads';

  TextColumn get id => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A chat message. `role`: user | assistant | system. `kind`: text | photo |
/// status | draft | question | result | confirm | error. `content_json` holds the
/// card (draft lines, question options, the answer to a question).
@DataClassName('AiMessage')
@TableIndex(name: 'idx_ai_messages_thread', columns: {#threadId, #createdAt})
class AiMessagesTable extends Table {
  @override
  String get tableName => 'ai_messages';

  TextColumn get id => text()();
  TextColumn get threadId => text()();
  TextColumn get role => text().withDefault(const Constant('user'))();
  TextColumn get kind => text().withDefault(const Constant('text'))();
  TextColumn get body => text().withDefault(const Constant(''))();
  TextColumn get contentJson => text().withDefault(const Constant('{}'))();
  TextColumn get jobId => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A unit of work for the hub. `state`: queued | running | needs_input |
/// draft_ready | committing | done | failed. `stage` is the live status line
/// ('reading receipt', 'matching categories', ...). Ids of everything a job
/// creates are derived from this id (`deriveId`), so a re-run is idempotent.
@DataClassName('AiJob')
@TableIndex(name: 'idx_ai_jobs_state', columns: {#state})
class AiJobsTable extends Table {
  @override
  String get tableName => 'ai_jobs';

  TextColumn get id => text()();
  TextColumn get threadId => text()();
  TextColumn get kind => text().withDefault(const Constant('receipt'))();
  TextColumn get state => text().withDefault(const Constant('queued'))();
  TextColumn get stage => text().withDefault(const Constant(''))();
  TextColumn get payloadJson => text().withDefault(const Constant('{}'))();
  TextColumn get error => text().nullable()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Everything one job wrote to the budget, so it can be undone as one.
@DataClassName('AiBatch')
@TableIndex(name: 'idx_ai_batches_job', columns: {#jobId})
class AiBatchesTable extends Table {
  @override
  String get tableName => 'ai_batches';

  TextColumn get id => text()();
  TextColumn get jobId => text()();
  TextColumn get threadId => text()();
  TextColumn get messageId => text().nullable()();
  TextColumn get summary => text().withDefault(const Constant(''))();
  TextColumn get undoneAt => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// One row a batch inserted / updated / reparented. `entity_type`:
/// transaction | category | action. `op`: insert | update | reparent.
@DataClassName('AiBatchItem')
@TableIndex(name: 'idx_ai_batch_items_batch', columns: {#batchId})
@TableIndex(name: 'idx_ai_batch_items_entity', columns: {#entityType, #entityId})
class AiBatchItemsTable extends Table {
  @override
  String get tableName => 'ai_batch_items';

  TextColumn get id => text()();
  TextColumn get batchId => text()();
  TextColumn get entityType => text()();
  TextColumn get entityId => text()();
  TextColumn get op => text().withDefault(const Constant('insert'))();
  TextColumn get beforeJson => text().nullable()();
  TextColumn get afterJson => text().nullable()();
  IntColumn get position => integer().withDefault(const Constant(0))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// An image that travels with a message. `data` is the (resized JPEG) bytes as
/// BASE64 TEXT (the sync rows are JSON; account icons do the same). It is
/// transient: once the hub has stored the original in its own folder it sets
/// `stored_on_hub_at` and every device clears `data`; the original is fetched
/// from the hub on demand.
@DataClassName('AiBlob')
@TableIndex(name: 'idx_ai_blobs_message', columns: {#messageId})
class AiBlobsTable extends Table {
  @override
  String get tableName => 'ai_blobs';

  TextColumn get id => text()();
  TextColumn get messageId => text().nullable()();
  TextColumn get jobId => text().nullable()();
  TextColumn get kind => text().withDefault(const Constant('receipt'))();
  TextColumn get mime => text().withDefault(const Constant('image/jpeg'))();
  TextColumn get data => text().nullable()();
  TextColumn get sha256 => text().withDefault(const Constant(''))();
  IntColumn get width => integer().nullable()();
  IntColumn get height => integer().nullable()();
  TextColumn get storedOnHubAt => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A learned receipt-text -> category mapping (and the unit / weight default for
/// it): what the user taught the assistant, applied before the model is asked.
@DataClassName('ProductAlias')
@TableIndex(name: 'idx_product_aliases_pattern', columns: {#pattern})
class ProductAliasesTable extends Table {
  @override
  String get tableName => 'product_aliases';

  TextColumn get id => text()();
  TextColumn get pattern => text()();
  TextColumn get categoryId => text().nullable()();
  TextColumn get unitOverride => text().nullable()();
  RealColumn get weightGramsDefault => real().nullable()();
  RealColumn get pieceDefault => real().nullable()();
  TextColumn get source => text().withDefault(const Constant('ai'))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Other things the user taught the assistant (a card's last 4 digits -> an
/// account, 'candies always go to Snacks', ...). `key` names the rule.
@DataClassName('AiRule')
@TableIndex(name: 'idx_ai_rules_key', columns: {#key})
class AiRulesMemoryTable extends Table {
  @override
  String get tableName => 'ai_rules_memory';

  TextColumn get id => text()();
  TextColumn get key => text()();
  TextColumn get valueJson => text().withDefault(const Constant('{}'))();
  TextColumn get sourceMessageId => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// The hub's own AI settings (model server address, model names, token, how
/// many receipts need a draft first, photo retention). DEVICE-LOCAL: not synced
/// and not in backups, so a token never leaves the machine it was typed on.
@DataClassName('AiSetting')
class AiSettingsTable extends Table {
  @override
  String get tableName => 'ai_settings';

  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

// ---- People (schema v21) --------------------------------------------------
//
// Contacts you keep in touch with. Interactions are NOT stored: they are the
// actions whose name mentions `+Name` (`domain/person_mentions.dart`).

/// A closeness level ("Family", "Friend"...); `color_index` 0..6 picks a colour.
@DataClassName('PersonCloseness')
class PeopleClosenessTable extends Table {
  @override
  String get tableName => 'people_closeness';

  TextColumn get id => text()();
  TextColumn get name => text()();
  IntColumn get colorIndex => integer().withDefault(const Constant(0))();
  IntColumn get position => integer().withDefault(const Constant(0))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A "Contact every" choice: [n] [unit] (days / weeks / months / years).
@DataClassName('PersonFrequency')
class PeopleFrequenciesTable extends Table {
  @override
  String get tableName => 'people_frequencies';

  TextColumn get id => text()();
  IntColumn get n => integer()();
  TextColumn get unit => text()();
  IntColumn get position => integer().withDefault(const Constant(0))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// A person. `icon` is an emoji or `png:<base64>`; the birthday is day + month
/// with an optional year.
@DataClassName('Person')
class PeopleTable extends Table {
  @override
  String get tableName => 'people';

  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get icon => text().nullable()();
  TextColumn get closenessId => text().nullable().references(
    PeopleClosenessTable,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get frequencyId => text().nullable().references(
    PeopleFrequenciesTable,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get birthDay => integer().nullable()();
  IntColumn get birthMonth => integer().nullable()();
  IntColumn get birthYear => integer().nullable()();
  TextColumn get note => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Synced key/value settings (People names and numbers; see
/// `domain/app_settings_service.dart`).
@DataClassName('AppSettingRow')
class AppSettingsTable extends Table {
  @override
  String get tableName => 'app_settings';

  TextColumn get key => text()();
  TextColumn get value => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {key};
}
