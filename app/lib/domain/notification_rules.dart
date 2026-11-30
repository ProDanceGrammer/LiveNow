import 'dart:convert';

import 'package:timezone/timezone.dart' as tz;

import '../core/local_time.dart';
import '../core/settings.dart';

/// Per-action notifications (schema v20, `actions.notifications`): a list of
/// "N units before the start". Pure rules: encoding, label and the moment each
/// entry fires. An all-day action counts from 00:00 of its day (in the app
/// zone). Needs the timezone database (see `initPostponeTimeZoneData`).

enum NotificationUnit { minutes, hours, days, weeks, months }

const int kMaxNotificationEntries = 20;
const int kMaxNotificationCount = 9999;

class NotificationEntry {
  const NotificationEntry(this.n, this.unit);

  final int n;
  final NotificationUnit unit;

  /// Stable text used in notification ids and as the entry's identity.
  String get key => '$n${unit.name}';

  /// Rough length used only to sort entries (a month is taken as 30 days).
  Duration get approxLength => switch (unit) {
    NotificationUnit.minutes => Duration(minutes: n),
    NotificationUnit.hours => Duration(hours: n),
    NotificationUnit.days => Duration(days: n),
    NotificationUnit.weeks => Duration(days: 7 * n),
    NotificationUnit.months => Duration(days: 30 * n),
  };

  /// "5 minutes", "1 hour".
  String get label {
    final word = unit.name;
    return n == 1 ? '$n ${word.substring(0, word.length - 1)}' : '$n $word';
  }

  @override
  bool operator ==(Object other) =>
      other is NotificationEntry && other.n == n && other.unit == unit;

  @override
  int get hashCode => Object.hash(n, unit);
}

/// The entries sorted by length, duplicates dropped, capped.
List<NotificationEntry> normalizeNotifications(
  Iterable<NotificationEntry> entries,
) {
  final seen = <NotificationEntry>{};
  final out = [
    for (final e in entries)
      if (e.n >= 1 && e.n <= kMaxNotificationCount && seen.add(e)) e,
  ];
  out.sort((a, b) {
    final c = a.approxLength.compareTo(b.approxLength);
    return c != 0 ? c : a.unit.index.compareTo(b.unit.index);
  });
  return out.length <= kMaxNotificationEntries
      ? out
      : out.sublist(0, kMaxNotificationEntries);
}

/// JSON text for the column; null for no entries.
String? encodeNotifications(Iterable<NotificationEntry> entries) {
  final list = normalizeNotifications(entries);
  if (list.isEmpty) return null;
  return jsonEncode([
    for (final e in list) {'n': e.n, 'u': e.unit.name},
  ]);
}

/// Reads the column; never throws (damaged text or entries are dropped).
List<NotificationEntry> decodeNotifications(String? json) {
  if (json == null || json.isEmpty) return const [];
  Object? decoded;
  try {
    decoded = jsonDecode(json);
  } on FormatException {
    return const [];
  }
  if (decoded is! List) return const [];
  final out = <NotificationEntry>[];
  for (final e in decoded) {
    if (e is! Map) continue;
    final n = e['n'];
    final u = e['u'];
    if (n is! num || n != n.truncate() || u is! String) continue;
    NotificationUnit? unit;
    for (final c in NotificationUnit.values) {
      if (c.name == u) unit = c;
    }
    if (unit == null) continue;
    out.add(NotificationEntry(n.toInt(), unit));
  }
  return normalizeNotifications(out);
}

/// "In 1 hour" for an entry's notification text.
String leadText(NotificationEntry e) => 'In ${e.label}';

/// The instant [entry] fires for an action starting at [startAt]: that long
/// before the start; for an all-day action before 00:00 of its day. Calendar
/// units (days, weeks, months) are calendar maths in the app zone.
DateTime leadMoment(
  DateTime startAt,
  NotificationEntry entry, {
  bool isAllDay = false,
}) {
  final base = isAllDay ? localDayStart(startAt) : startAt;
  switch (entry.unit) {
    case NotificationUnit.minutes:
      return base.subtract(Duration(minutes: entry.n));
    case NotificationUnit.hours:
      return base.subtract(Duration(hours: entry.n));
    case NotificationUnit.days:
      return _calendarBack(base, entry.n);
    case NotificationUnit.weeks:
      return _calendarBack(base, 7 * entry.n);
    case NotificationUnit.months:
      return calendarAddMonths(base, -entry.n);
  }
}

/// [days] calendar days back at the same local time of day (DST-safe).
DateTime _calendarBack(DateTime utc, int days) {
  final zone = tz.getLocation(AppSettings.timeZoneName);
  final l = tz.TZDateTime.from(utc, zone);
  return tz.TZDateTime(
    zone,
    l.year,
    l.month,
    l.day - days,
    l.hour,
    l.minute,
    l.second,
  ).toUtc();
}
