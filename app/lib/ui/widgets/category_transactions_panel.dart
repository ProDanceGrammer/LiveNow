import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/budget_rules.dart';
import '../../domain/budget_service.dart' show BudgetGroupException;
import '../../domain/budget_tx_view_rules.dart';
import '../budget_providers.dart';
import 'app_toast.dart';
import 'budget_dialogs.dart';
import 'budget_format.dart';
import 'label_icon.dart';
import 'param_icons.dart';
import 'transaction_picker_dialog.dart';

/// The transactions of one category (a group: of everything below it), newest
/// first: date, name, the sum in the counting currency and in the main
/// currency, with the totals on top. Shown beside the category's settings in
/// its edit dialog; a tap opens the transaction.
///
/// [scrollable] false (a phone, where the dialog scrolls as a whole) lists the
/// most recent [kPanelPhoneLimit] rows without an own scroll view.
class CategoryTransactionsPanel extends ConsumerWidget {
  const CategoryTransactionsPanel({
    super.key,
    required this.categoryId,
    this.scrollable = true,
  });

  final String categoryId;
  final bool scrollable;

  static const kPanelPhoneLimit = 30;

  /// "+": an existing transaction moves into this category (it takes the
  /// category's price, accounts and rates), or a new one is created here - the
  /// same flow as "Add transaction" in the action editor.
  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final pick = await TransactionPickerDialog.show(
      context,
      excludeCategoryId: categoryId,
      title: 'Add a transaction',
    );
    if (pick == null || !context.mounted) return;
    if (pick.createNew) {
      await BudgetTransactionDialog.show(context, categoryId: categoryId);
      return;
    }
    try {
      await ref
          .read(budgetServiceProvider)
          .updateTransaction(pick.item!.row.id, categoryId: categoryId);
    } on BudgetGroupException catch (e) {
      if (context.mounted) showInfoToast(rootOverlayOf(context), e.message);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(budgetViewProvider).value;
    final scheme = Theme.of(context).colorScheme;
    if (view == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final below = categoryWithDescendants({
          for (final c in view.categories) c.id: c.parentId,
        })[categoryId] ??
        {categoryId};
    final items = [
      for (final t in view.transactions)
        if (below.contains(t.row.categoryId)) t,
    ];
    final accts = {for (final a in view.accounts) a.id: budgetAcctFromRow(a)};
    final base = view.settings.baseCurrency;

    // The three totals (counting and interactional per currency, main as one
    // number) of this category's transactions - the same sums as the
    // Transactions tab - and the period's plan / fact.
    final totals = TxTotals();
    final amounts = <TxAmounts>[];
    for (final t in items) {
      final a = transactionAmounts(t.toRules(), accts);
      amounts.add(a);
      totals.add(
        a,
        countCurrency: view.accountById[t.row.accountCountId]?.currency ?? '',
        interactCurrency: view.accountById[t.row.accountUseId]?.currency,
      );
    }
    final figures = view.snapshot.byCategory[categoryId];
    final muted = TextStyle(color: scheme.onSurfaceVariant, fontSize: 12.5);

    String sums(Map<String, double> m) => [
      for (final e in m.entries)
        '${budgetMoney(e.value, sign: true)} ${e.key}'.trim(),
    ].join(', ');
    Widget row(Widget label, String value, Key key) => Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 30, child: label),
          Expanded(child: Text(value, key: key, style: muted)),
        ],
      ),
    );

    final header = Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Transactions (${items.length})',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              // Only a category without sub-categories can hold transactions.
              if (below.length <= 1)
                IconButton(
                  key: const ValueKey('category-tx-add'),
                  icon: const Icon(Icons.add),
                  tooltip: 'Add or create a transaction',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _add(context, ref),
                ),
            ],
          ),
          if (items.isNotEmpty) ...[
            const SizedBox(height: 2),
            row(
              const TxValueIcon(TxValue.counting, size: 16),
              sums(totals.counting),
              const ValueKey('category-tx-counting'),
            ),
            row(
              const TxValueIcon(TxValue.interactional, size: 16),
              totals.interact.isEmpty ? '—' : sums(totals.interact),
              const ValueKey('category-tx-interact'),
            ),
            row(
              const TxValueIcon(TxValue.main, size: 16),
              '${budgetMoney(totals.base, sign: true)} $base'
                  '${totals.noBase > 0 ? ' (${totals.noBase} without a rate)' : ''}',
              const ValueKey('category-tx-main'),
            ),
          ],
          if (figures != null) ...[
            const SizedBox(height: 6),
            // Plan, the gap, then Fact, for the budget settings period, read
            // like the Overview boards: `plan [plan] |gap| [fact] fact base`.
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PlanFactLine(
                    plan: budgetMoney(figures.planBase, sign: true),
                    diff: budgetMoney(
                      (figures.factBase - figures.planBase).abs(),
                    ),
                    fact: budgetMoney(figures.factBase, sign: true),
                    planNotCountedIn: view
                        .categoryById[figures.planOverriddenBy]
                        ?.name,
                    style: muted,
                    planKey: const ValueKey('category-tx-plan'),
                    diffKey: const ValueKey('category-tx-diff'),
                    factKey: const ValueKey('category-tx-fact'),
                  ),
                  Text(' $base', style: muted),
                ],
              ),
            ),
          ],
        ],
      ),
    );

    // A plain InkWell row (not a dense/compact ListTile: its fixed minimum
    // height overflowed by 3 px with the two-line amount on the right).
    Widget tile(int i) {
      final t = items[i];
      final a = amounts[i];
      final cur = view.accountById[t.row.accountCountId]?.currency ?? '';
      final name = t.row.name.isNotEmpty
          ? t.row.name
          : (view.categoryById[t.row.categoryId]?.name ?? 'No name');
      return InkWell(
        key: ValueKey('category-tx-${t.row.id}'),
        onTap: () => BudgetTransactionDialog.show(context, existing: t),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text(budgetDate(t.date), style: muted),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '${budgetMoney(a.count, sign: true)} $cur'.trim(),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (cur != base)
                    Text(
                      a.base == null
                          ? '— $base'
                          : '${budgetMoney(a.base!, sign: true)} $base',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final Widget body = items.isEmpty
        ? const Padding(
            padding: EdgeInsets.all(16),
            child: Text('No transactions in this category yet.'),
          )
        : scrollable
        ? ListView.builder(
            itemCount: items.length,
            itemBuilder: (_, i) => tile(i),
          )
        : Column(
            children: [
              for (var i = 0; i < items.length && i < kPanelPhoneLimit; i++)
                tile(i),
              if (items.length > kPanelPhoneLimit)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text('… and ${items.length - kPanelPhoneLimit} older'),
                ),
            ],
          );

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        mainAxisSize: scrollable ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [header, if (scrollable) Expanded(child: body) else body],
      ),
    );
  }
}
