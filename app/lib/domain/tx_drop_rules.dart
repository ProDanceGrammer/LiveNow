/// Drag and drop in the Transactions list: what dropping a transaction onto a
/// group means. Pure (no database): the screen builds a [TxDrop] per group
/// header and asks [txDropChanges] before accepting a transaction.
library;

import '../core/local_time.dart';

enum TxDropKind {
  /// Link to [TxDrop.actionId] (the transaction then takes the action's date).
  action,

  /// "No action": unlink; with [TxDrop.day] also move to that day (same
  /// time), else keep the date it had.
  unlink,

  /// A day header: an UNLINKED transaction moves to [TxDrop.day] (same time).
  day,

  /// A category group: change the category (accounts/rates follow it).
  category,
}

/// One drop target. [day] is any instant of the target's local day.
class TxDrop {
  const TxDrop.action(String this.actionId)
    : kind = TxDropKind.action,
      categoryId = null,
      day = null;
  const TxDrop.unlink({this.day})
    : kind = TxDropKind.unlink,
      actionId = null,
      categoryId = null;
  const TxDrop.day(DateTime this.day)
    : kind = TxDropKind.day,
      actionId = null,
      categoryId = null;
  const TxDrop.category(String this.categoryId)
    : kind = TxDropKind.category,
      actionId = null,
      day = null;

  final TxDropKind kind;
  final String? actionId;
  final String? categoryId;
  final DateTime? day;
}

/// True when dropping a transaction (its [actionId], [categoryId] and
/// effective [date]) on [drop] would change something it is allowed to
/// change; false = the drop is refused (same group, or a day header for a
/// transaction that follows its action's date).
bool txDropChanges(
  TxDrop drop, {
  required String? actionId,
  required String? categoryId,
  required DateTime date,
}) {
  bool sameDay(DateTime a, DateTime b) =>
      localDayStart(a) == localDayStart(b);
  return switch (drop.kind) {
    TxDropKind.action => actionId != drop.actionId,
    TxDropKind.unlink =>
      actionId != null || (drop.day != null && !sameDay(date, drop.day!)),
    TxDropKind.day => actionId == null && !sameDay(date, drop.day!),
    TxDropKind.category => categoryId != drop.categoryId,
  };
}
