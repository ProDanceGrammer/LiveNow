import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/core/local_time.dart';
import 'package:livenow/core/settings.dart';
import 'package:livenow/domain/people_rules.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:timezone/timezone.dart' as tz;

void main() {
  setUpAll(() {
    initPostponeTimeZoneData();
    AppSettings.setTimeZoneName('Europe/Istanbul');
  });

  initPostponeTimeZoneData();
  AppSettings.setTimeZoneName('Europe/Istanbul');
  final loc = tz.getLocation('Europe/Istanbul');
  DateTime local(int y, int m, int d, [int h = 0]) =>
      tz.TZDateTime(loc, y, m, d, h).toUtc();
  DateTime dayOf(int y, int m, int d) => local(y, m, d);

  Interaction at(DateTime s, {DateTime? e, bool allDay = false}) => Interaction(
    actionId: 'a${s.millisecondsSinceEpoch}',
    name: 'Meet +X',
    startAt: s,
    endAt: e,
    isAllDay: allDay,
    updatedAt: s,
  );

  final now = local(2026, 11, 10, 12);

  group('frequencyAdd', () {
    test('days, weeks', () {
      expect(frequencyAdd(local(2026, 1, 30, 15), 3, 'days'), dayOf(2026, 2, 2));
      expect(frequencyAdd(local(2026, 1, 30), 2, 'weeks'), dayOf(2026, 2, 13));
    });
    test('5 months and month-end clamp', () {
      expect(frequencyAdd(local(2026, 10, 15), 5, 'months'), dayOf(2027, 3, 15));
      expect(frequencyAdd(local(2026, 8, 31), 1, 'months'), dayOf(2026, 9, 30));
      expect(frequencyAdd(local(2026, 1, 31), 1, 'months'), dayOf(2026, 2, 28));
    });
    test('years: 29 Feb clamps', () {
      expect(frequencyAdd(local(2028, 2, 29), 1, 'years'), dayOf(2029, 2, 28));
    });
  });

  group('contact', () {
    final past = at(local(2026, 11, 1, 10), e: local(2026, 11, 1, 11));
    final future = at(local(2026, 11, 20, 10));
    const monthly = FrequencySpec(1, 'months');

    test('last contact ignores the future; planned is the earliest future', () {
      final ints = [future, past, at(local(2026, 12, 5))];
      expect(lastContact(ints, now), past.startAt);
      expect(nextPlanned(ints, now), future.startAt);
      expect(lastContact([future], now), isNull);
    });

    test('unscheduled interactions count by updatedAt', () {
      final u = Interaction(
        actionId: 'u',
        name: 'x',
        updatedAt: local(2026, 11, 3),
      );
      expect(lastContact([u], now), u.updatedAt);
    });

    test('next contact: planned beats the formula', () {
      expect(nextContact([past, future], now, monthly), dayOf(2026, 11, 20));
      expect(nextContact([past], now, monthly), dayOf(2026, 12, 1));
      expect(nextContact([past], now, null), isNull);
      expect(nextContact(const [], now, monthly), isNull);
    });

    test('days since / to next are whole local days, negative = overdue', () {
      expect(daysSince(local(2026, 11, 1, 23), now), 9);
      expect(daysSince(local(2026, 11, 10, 1), now), 0);
      expect(daysToNext(dayOf(2026, 11, 12), now), 2);
      expect(daysToNext(dayOf(2026, 11, 8), now), -2);
    });
  });

  group('scheduleDay', () {
    const weekly = FrequencySpec(1, 'weeks');
    test('last + frequency when not past', () {
      expect(scheduleDay(local(2026, 11, 8), weekly, now, 2), dayOf(2026, 11, 15));
      expect(scheduleDay(local(2026, 11, 3), weekly, now, 2), dayOf(2026, 11, 10));
    });
    test('overdue -> today + N', () {
      expect(scheduleDay(local(2026, 10, 1), weekly, now, 2), dayOf(2026, 11, 12));
    });
    test('no last contact or no frequency -> today + N', () {
      expect(scheduleDay(null, weekly, now, 3), dayOf(2026, 11, 13));
      expect(scheduleDay(local(2026, 11, 8), null, now, 2), dayOf(2026, 11, 12));
    });
  });

  group('birthday', () {
    test('today counts, past rolls to next year', () {
      expect(nextBirthday(10, 11, now), dayOf(2026, 11, 10));
      expect(nextBirthday(9, 11, now), dayOf(2027, 11, 9));
      expect(nextBirthday(31, 12, now), dayOf(2026, 12, 31));
    });
    test('29 Feb falls on 28 Feb in non-leap years', () {
      expect(nextBirthday(29, 2, now), dayOf(2027, 2, 28));
      expect(nextBirthday(29, 2, local(2027, 12, 1)), dayOf(2028, 2, 29));
      expect(nextBirthday(29, 2, local(2027, 2, 28)), dayOf(2027, 2, 28));
    });
    test('age', () {
      expect(ageOn(1990, dayOf(2027, 2, 28)), 37);
      expect(ageOn(null, dayOf(2027, 2, 28)), isNull);
    });
  });

  test('average duration of past timed interactions, else 60 min', () {
    expect(
      averageInteractionDuration(const [], now),
      const Duration(minutes: 60),
    );
    final a = at(local(2026, 11, 1, 10), e: local(2026, 11, 1, 11));
    final b = at(local(2026, 11, 2, 10), e: local(2026, 11, 2, 13));
    final futureTimed = at(local(2026, 11, 20, 10), e: local(2026, 11, 20, 20));
    final allDay = at(local(2026, 11, 3), allDay: true);
    expect(
      averageInteractionDuration([a, b, futureTimed, allDay], now),
      const Duration(hours: 2),
    );
  });

  test('birthdayScheduled by derived id or name within 365 days', () {
    final from = local(2026, 11, 10);
    expect(
      birthdayScheduled(
        birthdayName: 'Birthday of Mom',
        derivedIds: {'x'},
        actions: [const BirthdayAction('x', 'renamed', null)],
        nowUtc: now,
      ),
      isTrue,
    );
    expect(
      birthdayScheduled(
        birthdayName: 'Birthday of Mom',
        derivedIds: const {},
        actions: [
          BirthdayAction('y', 'birthday of mom', calendarAddDays(from, 100)),
        ],
        nowUtc: now,
      ),
      isTrue,
    );
    expect(
      birthdayScheduled(
        birthdayName: 'Birthday of Mom',
        derivedIds: const {},
        actions: [
          BirthdayAction('y', 'Birthday of Mom', calendarAddDays(from, 400)),
        ],
        nowUtc: now,
      ),
      isFalse,
    );
  });

  group('views', () {
    PersonRow row(
      String id,
      String name, {
      String? cl,
      int? clPos,
      String? fr,
      int? frPos,
      int? toNext,
      bool bd = false,
      bool sched = false,
      int? toSched,
      DateTime? last,
    }) => PersonRow(
      id: id,
      name: name,
      closenessId: cl,
      closenessPosition: clPos,
      frequencyId: fr,
      frequencyPosition: frPos,
      daysToNext: toNext,
      hasBirthday: bd,
      birthdayScheduled: sched,
      daysToScheduled: toSched,
      lastContact: last,
    );
    final rows = [
      row('1', 'Zed', cl: 'f', clPos: 0, toNext: 5, bd: true),
      row('2', '\u{1F642} Anna', cl: 'g', clPos: 2, toNext: -3, bd: true, sched: true),
      row('3', 'Bob'),
      row('4', 'Carl', cl: 'f', clPos: 0, fr: 'w', frPos: 0, toNext: -1),
    ];
    List<String> ids(List<PersonRow> r) => [for (final x in r) x.id];

    test('keep in touch needs birthday and closeness', () {
      expect(ids(rows.where(inKeepInTouch).toList()), ['1', '2']);
    });
    test('sort by name ignores emoji; descending flips', () {
      expect(ids(applyPeopleView(rows)), ['2', '3', '4', '1']);
      expect(
        ids(
          applyPeopleView(
            rows,
            sort: [const PeopleSortKey(PeopleSort.name, ascending: false)],
          ),
        ),
        ['1', '4', '3', '2'],
      );
    });
    test('sort by days to next puts nulls last in both directions', () {
      expect(
        ids(
          applyPeopleView(
            rows,
            sort: [const PeopleSortKey(PeopleSort.daysToNext)],
          ),
        ),
        ['2', '4', '1', '3'],
      );
      expect(
        ids(
          applyPeopleView(
            rows,
            sort: [
              const PeopleSortKey(PeopleSort.daysToNext, ascending: false),
            ],
          ),
        ),
        ['1', '4', '2', '3'],
      );
    });
    test('closeness sort by position, ties by name', () {
      expect(
        ids(
          applyPeopleView(
            rows,
            sort: [const PeopleSortKey(PeopleSort.closeness)],
          ),
        ),
        ['4', '1', '2', '3'],
      );
    });
    test('two levels: closeness first, then days to next; empty last per key',
        () {
      final r = [
        row('a', 'A', clPos: 1, toNext: 9),
        row('b', 'B', clPos: 0, toNext: 7),
        row('c', 'C', clPos: 0, toNext: 3),
        row('d', 'D', clPos: 0),
        row('e', 'E', toNext: 1),
        row('f', 'F', clPos: 1, toNext: 2),
      ];
      expect(
        ids(
          applyPeopleView(
            r,
            sort: [
              const PeopleSortKey(PeopleSort.closeness),
              const PeopleSortKey(PeopleSort.daysToNext),
            ],
          ),
        ),
        ['c', 'b', 'd', 'f', 'a', 'e'],
      );
      // Descending first level: still empty closeness last; second level asc.
      expect(
        ids(
          applyPeopleView(
            r,
            sort: [
              const PeopleSortKey(PeopleSort.closeness, ascending: false),
              const PeopleSortKey(PeopleSort.daysToNext),
            ],
          ),
        ),
        ['f', 'a', 'c', 'b', 'd', 'e'],
      );
    });
    test('days to scheduled sorts, empty last', () {
      final r = [
        row('a', 'A', toSched: 5),
        row('b', 'B'),
        row('c', 'C', toSched: 0),
      ];
      expect(
        ids(
          applyPeopleView(
            r,
            sort: [const PeopleSortKey(PeopleSort.daysToScheduled)],
          ),
        ),
        ['c', 'a', 'b'],
      );
      expect(
        ids(
          applyPeopleView(
            r,
            sort: [
              const PeopleSortKey(PeopleSort.daysToScheduled, ascending: false),
            ],
          ),
        ),
        ['a', 'c', 'b'],
      );
    });
    test('filters', () {
      List<String> f(PeopleFilter x) => ids(applyPeopleView(rows, filter: x));
      expect(f(const PeopleFilter(closenessIds: {'f'})), ['4', '1']);
      expect(f(const PeopleFilter(frequencyIds: {'w'})), ['4']);
      expect(f(const PeopleFilter(overdueOnly: true)), ['2', '4']);
      expect(f(const PeopleFilter(birthdayScheduled: true)), ['2']);
      expect(f(const PeopleFilter(birthdayScheduled: false)), ['3', '4', '1']);
      expect(f(const PeopleFilter(search: ' ANN ')), ['2']);
    });
  });
}
