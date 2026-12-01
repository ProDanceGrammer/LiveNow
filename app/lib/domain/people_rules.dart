import 'package:timezone/timezone.dart' as tz;

import '../core/local_time.dart';
import '../core/settings.dart';
import 'duration_rules.dart';
import 'name_sort.dart';

/// Pure rules of the People section. A "day" is the UTC instant of local
/// midnight in the app time zone (like `localDayStart`).

tz.Location get _loc => tz.getLocation(AppSettings.timeZoneName);

DateTime _day(int y, int m, int d) => tz.TZDateTime(_loc, y, m, d).toUtc();

/// Calendar date (as a UTC-midnight DateTime) of the local day of [utc].
DateTime _ymd(DateTime utc) {
  final l = tz.TZDateTime.from(utc, _loc);
  return DateTime.utc(l.year, l.month, l.day);
}

/// The local year (app zone) of the instant [utc].
int localYear(DateTime utc) => _ymd(utc).year;

/// One action that mentions a person.
class Interaction {
  const Interaction({
    required this.actionId,
    required this.name,
    this.startAt,
    this.endAt,
    this.isAllDay = false,
    this.updatedAt,
  });

  final String actionId;
  final String name;
  final DateTime? startAt;
  final DateTime? endAt;
  final bool isAllDay;
  final DateTime? updatedAt;

  /// When it happens: its start, else (unscheduled) when it last changed.
  DateTime? get at => startAt ?? updatedAt;
}

/// "Contact every" value.
class FrequencySpec {
  const FrequencySpec(this.n, this.unit);

  final int n;

  /// 'days' | 'weeks' | 'months' | 'years'.
  final String unit;
}

/// [day] plus [n] [unit] (calendar math; the day of month is clamped), as a
/// local day.
DateTime frequencyAdd(DateTime day, int n, String unit) {
  final start = localDayStart(day);
  switch (unit) {
    case 'days':
      return calendarAddDays(start, n);
    case 'weeks':
      return calendarAddDays(start, n * 7);
    case 'months':
      return localDayStart(calendarAddMonths(start, n));
    case 'years':
      return localDayStart(calendarAddMonths(start, n * 12));
  }
  throw ArgumentError('Unknown unit $unit');
}

/// The newest interaction up to [nowUtc]: its time, or null.
DateTime? lastContact(Iterable<Interaction> interactions, DateTime nowUtc) {
  DateTime? best;
  for (final i in interactions) {
    final at = i.at;
    if (at == null || at.isAfter(nowUtc)) continue;
    if (best == null || at.isAfter(best)) best = at;
  }
  return best;
}

/// The earliest interaction that starts after [nowUtc]: its start, or null.
DateTime? nextPlanned(Iterable<Interaction> interactions, DateTime nowUtc) {
  DateTime? best;
  for (final i in interactions) {
    final s = i.startAt;
    if (s == null || !s.isAfter(nowUtc)) continue;
    if (best == null || s.isBefore(best)) best = s;
  }
  return best;
}

/// The next contact day: the nearest planned one, else last + frequency, else
/// null.
DateTime? nextContact(
  Iterable<Interaction> interactions,
  DateTime nowUtc,
  FrequencySpec? frequency,
) {
  final planned = nextPlanned(interactions, nowUtc);
  if (planned != null) return localDayStart(planned);
  final last = lastContact(interactions, nowUtc);
  if (last == null || frequency == null) return null;
  return frequencyAdd(last, frequency.n, frequency.unit);
}

/// Whole local days from [last] to [nowUtc] (0 = today).
int daysSince(DateTime last, DateTime nowUtc) =>
    _ymd(nowUtc).difference(_ymd(last)).inDays;

/// Whole local days from [nowUtc] to [next]; negative = overdue.
int daysToNext(DateTime next, DateTime nowUtc) =>
    _ymd(next).difference(_ymd(nowUtc)).inDays;

/// Day for a scheduled meeting: last + frequency when that is today or later,
/// else today + [overdueDays] (also with no last contact or no frequency).
DateTime scheduleDay(
  DateTime? lastContact,
  FrequencySpec? frequency,
  DateTime today,
  int overdueDays,
) {
  final todayStart = localDayStart(today);
  final fallback = calendarAddDays(todayStart, overdueDays);
  if (lastContact == null || frequency == null) return fallback;
  final due = frequencyAdd(lastContact, frequency.n, frequency.unit);
  return due.isBefore(todayStart) ? fallback : due;
}

/// The next birthday on or after [today] (today counts); 29 Feb falls on
/// 28 Feb in a non-leap year.
DateTime nextBirthday(int day, int month, DateTime today) {
  final t = _ymd(today);
  DateTime inYear(int y) {
    final last = DateTime.utc(y, month + 1, 0).day;
    return _day(y, month, day > last ? last : day);
  }

  final thisYear = inYear(t.year);
  return _ymd(thisYear).isBefore(t) ? inYear(t.year + 1) : thisYear;
}

/// Age turned on [birthday] (null with no birth year).
int? ageOn(int? birthYear, DateTime birthday) =>
    birthYear == null ? null : _ymd(birthday).year - birthYear;

/// Mean length of the past timed interactions (with both ends), else 60 min.
Duration averageInteractionDuration(
  Iterable<Interaction> interactions,
  DateTime nowUtc,
) {
  var total = 0;
  var count = 0;
  for (final i in interactions) {
    if (i.isAllDay || i.startAt == null || i.endAt == null) continue;
    if (!i.endAt!.isBefore(nowUtc)) continue;
    final ms = i.endAt!.difference(i.startAt!).inMilliseconds;
    if (ms <= 0) continue;
    total += ms;
    count++;
  }
  if (count == 0) return defaultActionDuration;
  return Duration(milliseconds: total ~/ count);
}

/// An action that may be a person's birthday action.
class BirthdayAction {
  const BirthdayAction(this.id, this.name, this.startAt);

  final String id;
  final String name;
  final DateTime? startAt;
}

/// True when the next birthday (within 365 days of [nowUtc]) is scheduled:
/// an action with one of [derivedIds] exists, or an action named
/// [birthdayName] (or one of [alsoNames], e.g. the old name without `+`)
/// starts within the next 365 days.
bool birthdayScheduled({
  required String birthdayName,
  Iterable<String> alsoNames = const [],
  required Set<String> derivedIds,
  required Iterable<BirthdayAction> actions,
  required DateTime nowUtc,
}) {
  final from = localDayStart(nowUtc);
  final to = calendarAddDays(from, 365);
  final wanted = {
    birthdayName.trim().toLowerCase(),
    for (final n in alsoNames) n.trim().toLowerCase(),
  };
  for (final a in actions) {
    if (derivedIds.contains(a.id)) return true;
    final s = a.startAt;
    if (s != null &&
        !s.isBefore(from) &&
        s.isBefore(to) &&
        wanted.contains(a.name.trim().toLowerCase())) {
      return true;
    }
  }
  return false;
}

// ---- views ---------------------------------------------------------------

/// One computed row of the People list.
class PersonRow {
  const PersonRow({
    required this.id,
    required this.name,
    this.closenessId,
    this.closenessPosition,
    this.frequencyId,
    this.frequencyPosition,
    this.lastContact,
    this.nextContact,
    this.daysSince,
    this.daysToNext,
    this.daysToScheduled,
    this.nextBirthday,
    this.daysToBirthday,
    this.hasBirthday = false,
    this.birthdayScheduled = false,
    this.interactionCount = 0,
    this.newestInteraction,
  });

  final String id;
  final String name;
  final String? closenessId;
  final int? closenessPosition;
  final String? frequencyId;
  final int? frequencyPosition;
  final DateTime? lastContact;
  final DateTime? nextContact;
  final int? daysSince;
  final int? daysToNext;

  /// Whole days to the nearest planned future interaction (0 = today).
  final int? daysToScheduled;
  final DateTime? nextBirthday;
  final int? daysToBirthday;
  final bool hasBirthday;
  final bool birthdayScheduled;
  final int interactionCount;

  /// The most recent interaction's action name (by time), if any.
  final String? newestInteraction;

  bool get overdue => daysToNext != null && daysToNext! < 0;
}

/// "Keep in touch" view: a birthday AND a closeness.
bool inKeepInTouch(PersonRow r) => r.hasBirthday && r.closenessId != null;

enum PeopleSort {
  name,
  closeness,
  frequency,
  lastContact,
  daysToNext,
  daysToScheduled,
  nextBirthday,
}

/// One level of the multi-level sort.
class PeopleSortKey {
  const PeopleSortKey(this.field, {this.ascending = true});

  final PeopleSort field;
  final bool ascending;

  PeopleSortKey toggled() => PeopleSortKey(field, ascending: !ascending);

  @override
  bool operator ==(Object other) =>
      other is PeopleSortKey &&
      other.field == field &&
      other.ascending == ascending;

  @override
  int get hashCode => Object.hash(field, ascending);
}

/// The default sort: name, ascending.
const List<PeopleSortKey> kDefaultPeopleSort = [
  PeopleSortKey(PeopleSort.name),
];

class PeopleFilter {
  const PeopleFilter({
    this.closenessIds = const {},
    this.frequencyIds = const {},
    this.overdueOnly = false,
    this.birthdayScheduled,
    this.search = '',
  });

  /// Empty = any.
  final Set<String> closenessIds;
  final Set<String> frequencyIds;
  final bool overdueOnly;

  /// null = any; true = scheduled; false = not scheduled.
  final bool? birthdayScheduled;
  final String search;

  bool matches(PersonRow r) {
    if (closenessIds.isNotEmpty && !closenessIds.contains(r.closenessId)) {
      return false;
    }
    if (frequencyIds.isNotEmpty && !frequencyIds.contains(r.frequencyId)) {
      return false;
    }
    if (overdueOnly && !r.overdue) return false;
    if (birthdayScheduled != null && r.birthdayScheduled != birthdayScheduled) {
      return false;
    }
    final q = search.trim().toLowerCase();
    if (q.isNotEmpty && !r.name.toLowerCase().contains(q)) return false;
    return true;
  }
}

/// Filters and sorts [rows] by each key of [sort] in turn. Rows without a value
/// for a key go last (in either direction); the final tie-break is the name.
List<PersonRow> applyPeopleView(
  Iterable<PersonRow> rows, {
  PeopleFilter filter = const PeopleFilter(),
  List<PeopleSortKey> sort = kDefaultPeopleSort,
}) {
  final out = rows.where(filter.matches).toList();
  int? key(PersonRow r, PeopleSort f) => switch (f) {
    PeopleSort.name => null,
    PeopleSort.closeness => r.closenessPosition,
    PeopleSort.frequency => r.frequencyPosition,
    PeopleSort.lastContact => r.lastContact?.millisecondsSinceEpoch,
    PeopleSort.daysToNext => r.daysToNext,
    PeopleSort.daysToScheduled => r.daysToScheduled,
    PeopleSort.nextBirthday => r.nextBirthday?.millisecondsSinceEpoch,
  };
  out.sort((a, b) {
    for (final k in sort) {
      if (k.field == PeopleSort.name) {
        final c = compareIgnoringEmoji(a.name, b.name);
        if (c != 0) return k.ascending ? c : -c;
        continue;
      }
      final ka = key(a, k.field);
      final kb = key(b, k.field);
      if (ka == null && kb != null) return 1;
      if (kb == null && ka != null) return -1;
      if (ka != null && kb != null && ka != kb) {
        return k.ascending ? ka.compareTo(kb) : kb.compareTo(ka);
      }
    }
    return compareIgnoringEmoji(a.name, b.name);
  });
  return out;
}
