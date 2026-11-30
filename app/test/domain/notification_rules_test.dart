import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/domain/notification_rules.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/domain/template_payload.dart';
import 'package:livenow/core/settings.dart';
import 'package:livenow/ui/time_format.dart';

// Europe/Istanbul is UTC+3 all year, so 21:00Z reads 00:00 the next day.
void main() {
  setUpAll(initPostponeTimeZoneData);

  group('encode / decode', () {
    test('sorted by length, duplicates dropped, null when empty', () {
      final json = encodeNotifications(const [
        NotificationEntry(1, NotificationUnit.weeks),
        NotificationEntry(5, NotificationUnit.minutes),
        NotificationEntry(1, NotificationUnit.hours),
        NotificationEntry(5, NotificationUnit.minutes),
      ]);
      expect(
        json,
        '[{"n":5,"u":"minutes"},{"n":1,"u":"hours"},{"n":1,"u":"weeks"}]',
      );
      expect(decodeNotifications(json).map((e) => e.label), [
        '5 minutes',
        '1 hour',
        '1 week',
      ]);
      expect(encodeNotifications(const []), isNull);
    });

    test('damaged text decodes to nothing and never throws', () {
      expect(decodeNotifications(null), isEmpty);
      expect(decodeNotifications('not json'), isEmpty);
      expect(decodeNotifications('{"n":1}'), isEmpty);
      expect(
        decodeNotifications(
          '[{"n":1,"u":"years"},{"n":0,"u":"hours"},{"n":"x","u":"days"},3,'
          '{"n":2,"u":"days"}]',
        ).map((e) => e.key),
        ['2days'],
      );
    });

    test('labels use the singular for 1', () {
      expect(const NotificationEntry(1, NotificationUnit.months).label, '1 month');
      expect(const NotificationEntry(3, NotificationUnit.days).label, '3 days');
      expect(leadText(const NotificationEntry(1, NotificationUnit.hours)), 'In 1 hour');
    });
  });

  group('leadMoment', () {
    test('minutes and hours before a timed start', () {
      final start = DateTime.utc(2026, 11, 30, 15, 0);
      expect(
        leadMoment(start, const NotificationEntry(5, NotificationUnit.minutes)),
        DateTime.utc(2026, 11, 30, 14, 55),
      );
      expect(
        leadMoment(start, const NotificationEntry(1, NotificationUnit.hours)),
        DateTime.utc(2026, 11, 30, 14, 0),
      );
    });

    test('days and weeks keep the local time of day', () {
      final start = DateTime.utc(2026, 11, 30, 15, 0);
      expect(
        leadMoment(start, const NotificationEntry(2, NotificationUnit.days)),
        DateTime.utc(2026, 11, 28, 15, 0),
      );
      expect(
        leadMoment(start, const NotificationEntry(1, NotificationUnit.weeks)),
        DateTime.utc(2026, 11, 23, 15, 0),
      );
    });

    test('months are calendar months (day clamped to the shorter month)', () {
      // 31 March 12:00 local -> 28 February (2026 is no leap year).
      final start = utcFromWall(DateTime.utc(2026, 3, 31, 12));
      final m = leadMoment(start, const NotificationEntry(1, NotificationUnit.months));
      expect(wallFromUtc(m), DateTime.utc(2026, 2, 28, 12));
      final y = leadMoment(
        utcFromWall(DateTime.utc(2026, 1, 15, 9, 30)),
        const NotificationEntry(2, NotificationUnit.months),
      );
      expect(wallFromUtc(y), DateTime.utc(2025, 11, 15, 9, 30));
    });

    test('an all-day action counts from 00:00 of its day', () {
      // The all-day action of 5 Dec is stored as local midnight.
      final day = utcFromWall(DateTime.utc(2026, 12, 5));
      expect(AppSettings.timeZoneName, isNotEmpty);
      expect(
        wallFromUtc(
          leadMoment(
            day,
            const NotificationEntry(1, NotificationUnit.hours),
            isAllDay: true,
          ),
        ),
        DateTime.utc(2026, 12, 4, 23),
      );
      // Even when the stored instant is not exactly midnight.
      final noon = utcFromWall(DateTime.utc(2026, 12, 5, 12));
      expect(
        wallFromUtc(
          leadMoment(
            noon,
            const NotificationEntry(1, NotificationUnit.days),
            isAllDay: true,
          ),
        ),
        DateTime.utc(2026, 12, 4),
      );
    });
  });

  test('the template payload keeps notifications and drops wrong types', () {
    final ok = decodeTemplatePayload(
      '{"name":"T","notifications":"[{\\"n\\":1,\\"u\\":\\"hours\\"}]",'
      '"notificationsOff":true}',
      fallbackName: 'x',
    );
    expect(ok['notifications'], '[{"n":1,"u":"hours"}]');
    expect(ok['notificationsOff'], true);
    final bad = decodeTemplatePayload(
      '{"name":"T","notifications":5,"notificationsOff":"yes"}',
      fallbackName: 'x',
    );
    expect(bad.containsKey('notifications'), isFalse);
    expect(bad.containsKey('notificationsOff'), isFalse);
  });
}
