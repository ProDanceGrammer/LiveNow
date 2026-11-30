import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/domain/notification_rules.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/domain/reminder_plan.dart';

ReminderSource a(
  String id, {
  DateTime? s,
  DateTime? e,
  bool allDay = false,
  String name = 'x',
  List<NotificationEntry> leads = const [],
  bool muted = false,
}) => ReminderSource(
  id: id,
  name: name,
  startAt: s,
  endAt: e,
  isAllDay: allDay,
  notifications: leads,
  muted: muted,
);

void main() {
  setUpAll(initPostponeTimeZoneData);
  final now = DateTime.utc(2026, 10, 11, 12);
  DateTime t(int minutes) => now.add(Duration(minutes: minutes));

  test('start and end moments, soonest first', () {
    final plan = planReminders([
      a('b', s: t(30), e: t(60)),
      a('a', s: t(10), e: t(20)),
    ], now);
    expect(
      [for (final m in plan) (m.actionId, m.kind)],
      [
        ('a', ReminderKind.start),
        ('a', ReminderKind.end),
        ('b', ReminderKind.start),
        ('b', ReminderKind.end),
      ],
    );
  });

  test('a running action only gets its end; past moments are dropped', () {
    final plan = planReminders([a('r', s: t(-30), e: t(15))], now);
    expect([for (final m in plan) m.kind], [ReminderKind.end]);
    expect(planReminders([a('p', s: t(-60), e: t(-10))], now), isEmpty);
  });

  test('all-day and unscheduled actions get nothing', () {
    expect(
      planReminders([a('d', s: t(10), e: null, allDay: true), a('n')], now),
      isEmpty,
    );
  });

  test('an end equal to the start is one notification', () {
    final plan = planReminders([a('z', s: t(5), e: t(5))], now);
    expect(plan.length, 1);
    expect(plan.single.kind, ReminderKind.start);
  });

  test('the limit keeps only the nearest', () {
    final many = [
      for (var i = 0; i < 30; i++) a('id$i', s: t(i + 1), e: t(i + 2)),
    ];
    final plan = planReminders(many, now, limit: 5);
    expect(plan.length, 5);
    expect(plan.first.at, t(1));
  });

  test('notification ids are stable, positive and differ per kind', () {
    final m1 = ReminderMoment(
      actionId: 'abc',
      kind: ReminderKind.start,
      at: t(1),
      title: 't',
    );
    final m2 = ReminderMoment(
      actionId: 'abc',
      kind: ReminderKind.end,
      at: t(1),
      title: 't',
    );
    expect(m1.notificationId, m1.notificationId);
    expect(m1.notificationId, isNot(m2.notificationId));
    expect(m1.notificationId, inInclusiveRange(0, 0x7FFFFFFF));
  });

  group('per-action notifications', () {
    const hour = NotificationEntry(1, NotificationUnit.hours);
    const five = NotificationEntry(5, NotificationUnit.minutes);

    test('a lead moment per entry, between now and the start', () {
      final plan = planReminders([
        a('x', s: t(180), e: t(240), leads: [hour, five], name: 'Dentist'),
      ], now);
      expect(
        [for (final m in plan) (m.kind, m.at, m.lead?.key)],
        [
          (ReminderKind.lead, t(120), '1hours'),
          (ReminderKind.lead, t(175), '5minutes'),
          (ReminderKind.start, t(180), null),
          (ReminderKind.end, t(240), null),
        ],
      );
      expect(plan.first.title, 'Dentist');
    });

    test('a lead that is already past is dropped', () {
      final plan = planReminders([a('x', s: t(30), leads: [hour])], now);
      expect([for (final m in plan) m.kind], [ReminderKind.start]);
    });

    test('a muted action gets nothing: no start, end or leads', () {
      expect(
        planReminders([
          a('m', s: t(180), e: t(240), leads: [hour], muted: true),
          a('allday', s: t(600), allDay: true, leads: [five], muted: true),
        ], now),
        isEmpty,
      );
    });

    test('ids are stable per action and entry, and differ between them', () {
      List<int> ids() => [
        for (final m in planReminders([
          a('x', s: t(180), e: t(240), leads: [hour, five]),
        ], now))
          m.notificationId,
      ];
      expect(ids(), ids());
      expect(ids().toSet().length, 4);
      final other = planReminders([a('y', s: t(180), leads: [hour])], now);
      final mine = planReminders([a('x', s: t(180), leads: [hour])], now);
      expect(other.first.notificationId, isNot(mine.first.notificationId));
    });

    test('an all-day action has only lead moments, from 00:00 of its day', () {
      // The day starts 9 h after now (21:00Z = 00:00 Istanbul).
      final midnight = DateTime.utc(2026, 10, 11, 21);
      final plan = planReminders([
        a('d', s: midnight, allDay: true, leads: [hour, five]),
      ], now);
      expect([for (final m in plan) m.kind], [
        ReminderKind.lead,
        ReminderKind.lead,
      ]);
      expect(plan.first.at, DateTime.utc(2026, 10, 11, 20));
      expect(plan.last.at, DateTime.utc(2026, 10, 11, 20, 55));
    });

    test('an all-day action without notifications still gets nothing', () {
      expect(planReminders([a('d', s: t(600), allDay: true)], now), isEmpty);
    });
  });
}
