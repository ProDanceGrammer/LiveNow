import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/time_format.dart';

// Europe/Istanbul is UTC+3 all year, so 15:00Z reads 18:00.
void main() {
  setUpAll(initPostponeTimeZoneData);

  final start = DateTime.utc(2026, 11, 30, 15);

  test('same day: one date, the time range and the length', () {
    expect(
      formatWhenLine(start, start.add(const Duration(minutes: 5)), false),
      'When: 30-11-2026 18:00-18:05 (5 min)',
    );
  });

  test('another day: both dates', () {
    expect(
      formatWhenLine(start, start.add(const Duration(hours: 15)), false),
      'When: 30-11-2026 18:00 - 01-12-2026 09:00 (15 hours)',
    );
  });

  test('all-day shows the date only', () {
    expect(
      formatWhenLine(DateTime.utc(2026, 11, 29, 21), null, true),
      'When: 30-11-2026 (all day)',
    );
  });

  test('unscheduled', () {
    expect(formatWhenLine(null, null, false), 'When: not set');
    expect(formatWhenLine(null, null, true), 'When: not set');
  });

  test('a start without an end gets the default hour', () {
    expect(
      formatWhenLine(start, null, false),
      'When: 30-11-2026 18:00 (1 hour)',
    );
  });
}
