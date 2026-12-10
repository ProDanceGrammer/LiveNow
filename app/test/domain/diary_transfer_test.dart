import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/timezone.dart' as tz;

import 'package:livenow/core/settings.dart';
import 'package:livenow/domain/diary_transfer.dart';
import 'package:livenow/domain/postpone_rules.dart';

DiaryAction _a(String id, String name, int hour) =>
    DiaryAction(id: id, name: name, startAt: DateTime.utc(2026, 10, 9, hour));

void main() {
  setUpAll(initPostponeTimeZoneData);

  group('pastTense', () {
    test('regular, e, consonant+y, doubling', () {
      expect(pastTense('Implement'), 'Implemented');
      expect(pastTense('Fix'), 'Fixed');
      expect(pastTense('Create'), 'Created');
      expect(pastTense('Study'), 'Studied');
      expect(pastTense('Play'), 'Played');
      expect(pastTense('Stop'), 'Stopped');
      expect(pastTense('Plan'), 'Planned');
      expect(pastTense('Add'), 'Added');
      expect(pastTense('Test'), 'Tested');
    });

    test('irregular keeps the capital letter', () {
      expect(pastTense('Make'), 'Made');
      expect(pastTense('write'), 'wrote');
    });

    test('already past, acronyms and non-Latin words stay', () {
      expect(pastTense('Fixed'), 'Fixed');
      expect(pastTense('API'), 'API');
      expect(pastTense('Розробка'), 'Розробка');
      expect(pastTense('2fa'), '2fa');
    });
  });

  group('buildDiary', () {
    test('the example: groups by first tag, dedupes [#n], past tense', () {
      final result = buildDiary([
        _a('1', '[Target:Jeremy] [JBT:DK-2004] Implement feature', 13),
        _a('2', '[Target:Donald] [JBT:DK-8492] Implement feature', 12),
        _a('3', '[#1] [Target:Jeremy] [JBT:DK-9358] Implement feature', 10),
        _a('4', '[#2] [Target:Jeremy] [JBT:DK-9358] Implement feature', 11),
      ], const []);

      expect([for (final g in result.groups) g.tag], [
        '[Target:Jeremy]',
        '[Target:Donald]',
      ]);
      expect([for (final i in result.groups[0].items) i.text], [
        '[JBT:DK-2004] Implemented feature.',
        '[JBT:DK-9358] Implemented feature.',
      ]);
      expect([for (final i in result.groups[1].items) i.text], [
        '[JBT:DK-8492] Implemented feature.',
      ]);
      // Every variant becomes a Previous action, duplicates included.
      expect(result.matchedIds.toSet(), {'1', '2', '3', '4'});
    });

    test('inside a group: by tag name (numbers as numbers), then by time', () {
      final result = buildDiary([
        _a('1', '[Client:Kato] [KBT:CS-4852] Check updates', 10),
        _a('2', '[Client:Kato] [KBT:CS-4853] Build DL', 11),
        _a('3', '[Client:Kato] [KBT:CS-4852] Fix issue', 13),
        _a('4', '[Client:Kato] [KBT:CS-999] Look', 14),
      ], const []);
      expect([for (final i in result.groups.single.items) i.text], [
        '[KBT:CS-999] Looked.',
        '[KBT:CS-4852] Checked updates.',
        '[KBT:CS-4852] Fixed issue.',
        '[KBT:CS-4853] Built DL.',
      ]);
    });

    test('untagged actions are left out; codes restrict by key or exact tag', () {
      final actions = [
        _a('a', 'Breakfast', 8),
        _a('b', '[KBT:CS-1] Review pull request', 9),
        _a('c', '[Home] Clean kitchen', 10),
      ];
      expect(buildDiary(actions, const []).matchedIds, ['b', 'c']);
      expect(buildDiary(actions, ['kbt']).matchedIds, ['b']);
      expect(buildDiary(actions, ['kbt:cs-1']).matchedIds, ['b']);
      expect(buildDiary(actions, ['kbt:cs-2']).matchedIds, isEmpty);
      expect(buildDiary(actions, ['home']).groups.single.items.single.text,
          'Cleaned kitchen.');
    });

    test('a renamed chain is one line with the newest name', () {
      final result = buildDiary([
        _a('1', '[#1] [KBT:CS-1] Check old thing', 9),
        _a('2', '[#2] [KBT:CS-1] Check old thing', 10),
        _a('3', '[#3] [kbt : cs-1] Review new thing', 11),
      ], const []);
      expect(result.groups.length, 1);
      expect(result.groups.single.tag, '[kbt : cs-1]');
      expect([for (final i in result.groups.single.items) i.text], [
        'Reviewed new thing.',
      ]);
      expect(result.matchedIds, ['1', '2', '3']);
    });

    test('different tasks with the same tags stay separate lines', () {
      final result = buildDiary([
        _a('1', '[#1] [A:Tag1] [B:Tag2] process 1', 9),
        _a('2', '[#2] [A:Tag1] [B:Tag2] process 1', 10),
        _a('3', '[#1] [A:Tag1] [B:Tag2] process 2', 11),
        _a('4', '[#1] [A:Tag3] [B:Tag4] process 1', 12),
        _a('5', '[#2] [A:Tag3] [B:Tag4] process 1', 13),
        _a('6', '[#1] [A:Tag3] [B:Tag4] process 2', 14),
      ], const []);
      expect([for (final g in result.groups) g.tag], ['[A:Tag1]', '[A:Tag3]']);
      expect([for (final i in result.groups[0].items) i.text], [
        '[B:Tag2] processed 1.',
        '[B:Tag2] processed 2.',
      ]);
      expect([for (final i in result.groups[1].items) i.text], [
        '[B:Tag4] processed 1.',
        '[B:Tag4] processed 2.',
      ]);
      expect(result.matchedIds.length, 6);
    });

    test('interleaved runs: [#2] joins the chain with the same text', () {
      final result = buildDiary([
        _a('1', '[#1] [A:T] [B:U] check p1', 9),
        _a('2', '[#1] [A:T] [B:U] check p2', 10),
        _a('3', '[#2] [A:T] [B:U] check p1', 11),
      ], const []);
      expect([for (final i in result.groups.single.items) i.text], [
        '[B:U] checked p2.',
        '[B:U] checked p1.',
      ]);
    });

    test('a window starting at [#3] is one line', () {
      final result = buildDiary([
        _a('1', '[#3] [A:T] Check thing', 9),
        _a('2', '[#4] [A:T] Check thing', 10),
      ], const []);
      expect(result.groups.single.items.length, 1);
    });

    test('group key ignores case and spaces; other values are other groups', () {
      final result = buildDiary([
        _a('1', '[KBT:CS-12] First', 9),
        _a('2', '[kbt:cs-12] Second', 10),
        _a('3', '[KBT : CS-12] Third', 11),
        _a('4', '[KBT:CS-13] Fourth', 12),
      ], const []);
      expect([for (final g in result.groups) g.tag], [
        '[KBT : CS-12]',
        '[KBT:CS-13]',
      ]);
      expect(result.groups[0].items.length, 3);
    });

    test('a trailing period is not doubled; nothing matched = empty', () {
      final r = buildDiary([_a('x', '[A] Fix bug.', 9)], const []);
      expect(r.groups.single.items.single.text, 'Fixed bug.');
      expect(buildDiary(const [], const []).isEmpty, isTrue);
    });
  });

  test('parseBlockCodes splits on commas and spaces', () {
    expect(parseBlockCodes(' KBT, Target:Jeremy ;home '), [
      'kbt',
      'target:jeremy',
      'home',
    ]);
    expect(parseBlockCodes(null), isEmpty);
  });

  group('previousWorkingDay', () {
    late final tz.Location loc;
    setUpAll(() => loc = tz.getLocation(AppSettings.timeZoneName));
    const monFri = {1, 2, 3, 4, 5};

    test('Monday goes back to Friday (Istanbul day)', () {
      final monday = DateTime.utc(2026, 10, 12, 7); // 10:00 Istanbul
      final r = previousWorkingDay(monday, monFri, loc)!;
      expect(r.startUtc, DateTime.utc(2026, 10, 8, 21));
      expect(r.endUtc, DateTime.utc(2026, 10, 9, 21));
    });

    test('Wednesday goes back to Tuesday; custom days are honoured', () {
      final wed = DateTime.utc(2026, 10, 14, 7);
      expect(previousWorkingDay(wed, monFri, loc)!.startUtc,
          DateTime.utc(2026, 10, 12, 21));
      // Only Saturday works: from Wednesday the latest Saturday is the 10th.
      expect(previousWorkingDay(wed, const {6}, loc)!.startUtc,
          DateTime.utc(2026, 10, 9, 21));
    });

    test('no working day at all gives null', () {
      expect(previousWorkingDay(DateTime.utc(2026, 10, 12), const {}, loc),
          isNull);
    });
  });

  group('sameDiaryKey', () {
    test('ignores case, [#n] prefix and Blocks order/case', () {
      final k = sameDiaryKey('Daily call', 'KBT, Target:Jeremy');
      expect(sameDiaryKey('[#2] daily CALL', 'target:jeremy kbt'), k);
      expect(sameDiaryKey('Daily call', 'KBT'), isNot(k));
      expect(sameDiaryKey('Daily call', null), sameDiaryKey('Daily call', ''));
      expect(sameDiaryKey('Weekly call', 'KBT, Target:Jeremy'), isNot(k));
    });
  });

  group('diaryWindow', () {
    late final tz.Location loc;
    setUpAll(() => loc = tz.getLocation(AppSettings.timeZoneName));
    const monFri = {1, 2, 3, 4, 5};
    final fri10 = DateTime.utc(2026, 10, 9, 7); // 10:00 Istanbul
    final fri11 = DateTime.utc(2026, 10, 9, 8);
    final mon10 = DateTime.utc(2026, 10, 12, 7);

    test('Friday 10-11 to Monday 10:00', () {
      final w = diaryWindow(
        selfStart: mon10,
        now: DateTime.utc(2026, 10, 20),
        previous: DiaryPrevious(startAt: fri10, endAt: fri11),
        weekdays: monFri,
        location: loc,
      )!;
      expect(w.startUtc, fri11);
      expect(w.endUtc, mon10);
      expect(w.fromPrevious, isTrue);
    });

    test('capped at 14 days', () {
      final old = DateTime.utc(2026, 8, 1, 7);
      final w = diaryWindow(
        selfStart: mon10,
        now: mon10,
        previous: DiaryPrevious(
          startAt: old,
          endAt: old.add(const Duration(hours: 1)),
        ),
        weekdays: monFri,
        location: loc,
      )!;
      expect(w.startUtc, mon10.subtract(const Duration(days: 14)));
    });

    test('no previous: the previous working day', () {
      final w = diaryWindow(
        selfStart: mon10,
        now: mon10,
        previous: null,
        weekdays: monFri,
        location: loc,
      )!;
      expect(w.fromPrevious, isFalse);
      expect(w.startUtc, DateTime.utc(2026, 10, 8, 21));
      expect(w.endUtc, DateTime.utc(2026, 10, 9, 21));
    });

    test('no previous and no working day: null', () {
      expect(
        diaryWindow(
          selfStart: mon10,
          now: mon10,
          previous: null,
          weekdays: const {},
          location: loc,
        ),
        isNull,
      );
    });

    test('previous without an end lasts its default length', () {
      final w = diaryWindow(
        selfStart: mon10,
        now: mon10,
        previous: DiaryPrevious(startAt: fri10),
        weekdays: monFri,
        location: loc,
      )!;
      expect(w.startUtc, fri10.add(const Duration(hours: 1)));
      final w2 = diaryWindow(
        selfStart: mon10,
        now: mon10,
        previous: DiaryPrevious(startAt: fri10, legacyMinutes: 30),
        weekdays: monFri,
        location: loc,
      )!;
      expect(w2.startUtc, fri10.add(const Duration(minutes: 30)));
    });

    test('previous overlapping this action uses its start', () {
      final w = diaryWindow(
        selfStart: mon10,
        now: mon10,
        previous: DiaryPrevious(
          startAt: DateTime.utc(2026, 10, 12, 6),
          endAt: DateTime.utc(2026, 10, 12, 8),
        ),
        weekdays: monFri,
        location: loc,
      )!;
      expect(w.startUtc, DateTime.utc(2026, 10, 12, 6));
      expect(w.endUtc, mon10);
    });

    test('unscheduled self ends at now', () {
      final now = DateTime.utc(2026, 10, 13, 9);
      final w = diaryWindow(
        selfStart: null,
        now: now,
        previous: DiaryPrevious(startAt: fri10, endAt: fri11),
        weekdays: monFri,
        location: loc,
      )!;
      expect(w.endUtc, now);
    });
  });

  group('touchesWindow', () {
    late final tz.Location loc;
    setUpAll(() => loc = tz.getLocation(AppSettings.timeZoneName));
    final ws = DateTime.utc(2026, 10, 9, 8); // Fri 11:00 Istanbul
    final we = DateTime.utc(2026, 10, 12, 7); // Mon 10:00 Istanbul

    bool t(DateTime? s, DateTime? e, {bool allDay = false}) => touchesWindow(
      startAt: s,
      endAt: e,
      isAllDay: allDay,
      windowStart: ws,
      windowEnd: we,
      location: loc,
    );

    test('ending exactly at the window start is out', () {
      expect(t(DateTime.utc(2026, 10, 9, 7), ws), isFalse);
    });
    test('spanning the start is in', () {
      expect(t(DateTime.utc(2026, 10, 9, 7), DateTime.utc(2026, 10, 9, 9)),
          isTrue);
    });
    test('running at the window end is in; starting at it is out', () {
      expect(t(DateTime.utc(2026, 10, 12, 6), DateTime.utc(2026, 10, 12, 9)),
          isTrue);
      expect(t(we, DateTime.utc(2026, 10, 12, 9)), isFalse);
    });
    test('no end uses the default length', () {
      expect(t(DateTime.utc(2026, 10, 9, 7, 30), null), isTrue);
      expect(t(DateTime.utc(2026, 10, 9, 5), null), isFalse);
    });
    test('all-day by its Istanbul day', () {
      // Saturday 10th, stored as its midnight in Istanbul.
      expect(t(DateTime.utc(2026, 10, 9, 21), null, allDay: true), isTrue);
      // Monday 12th starts 00:00 < 10:00: in.
      expect(t(DateTime.utc(2026, 10, 11, 21), null, allDay: true), isTrue);
      // Tuesday: out.
      expect(t(DateTime.utc(2026, 10, 12, 21), null, allDay: true), isFalse);
      // Friday: its day touches the window (ends after 11:00).
      expect(t(DateTime.utc(2026, 10, 8, 21), null, allDay: true), isTrue);
      // Thursday: out.
      expect(t(DateTime.utc(2026, 10, 7, 21), null, allDay: true), isFalse);
    });
  });

  test('diaryWindowLabel', () {
    final loc = tz.getLocation(AppSettings.timeZoneName);
    expect(
      diaryWindowLabel(
        DateTime.utc(2026, 10, 9, 8),
        DateTime.utc(2026, 10, 12, 7),
        loc,
      ),
      'from Fri 09.10 11:00 to Mon 12.10 10:00',
    );
  });
}
