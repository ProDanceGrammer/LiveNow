import 'package:flutter/cupertino.dart' show CupertinoDatePicker;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/widgets/quick_time_edit_dialog.dart';

// Europe/Istanbul is UTC+3 all year, so 11:30Z reads 14:30. The default test
// surface (800x600) is the PHONE layout: the wheel instead of keyboard segments.
void main() {
  setUpAll(initPostponeTimeZoneData);

  Future<void> open(
    WidgetTester tester, {
    required DateTime start,
    DateTime? end,
    bool isAllDay = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QuickTimeEditDialog(
            key: ValueKey<String>('d-$isAllDay'),
            initialStart: start,
            initialEnd: end,
            isAllDay: isAllDay,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  CupertinoDatePicker wheel(WidgetTester tester) =>
      tester.widget<CupertinoDatePicker>(find.byType(CupertinoDatePicker));

  testWidgets('an End later than the Start shows no error (local wheel value)', (
    tester,
  ) async {
    await open(
      tester,
      start: DateTime.utc(2026, 5, 1, 11, 30),
      end: DateTime.utc(2026, 5, 1, 11, 35),
    );
    await tester.tap(find.byKey(const ValueKey('time-chip-end')));
    await tester.pump();
    // The wheel reports LOCAL DateTimes; 14:35 is five minutes after the
    // start's 14:30 wall reading, whatever the machine's own zone is.
    wheel(tester).onDateTimeChanged(DateTime(2026, 5, 1, 14, 35));
    await tester.pump();
    expect(find.byKey(const ValueKey('time-error')), findsNothing);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('time-save')))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('an End truly before the Start still shows the error', (
    tester,
  ) async {
    await open(
      tester,
      start: DateTime.utc(2026, 5, 1, 11, 30),
      end: DateTime.utc(2026, 5, 1, 11, 35),
    );
    await tester.tap(find.byKey(const ValueKey('time-chip-end')));
    await tester.pump();
    wheel(tester).onDateTimeChanged(DateTime(2026, 5, 1, 14, 20));
    await tester.pump();
    expect(find.text('End is before start'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('time-save')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('the all-day wheel shows the weekday, the timed one does not', (
    tester,
  ) async {
    await open(tester, start: DateTime.utc(2026, 5, 1), isAllDay: true);
    expect(wheel(tester).showDayOfWeek, isTrue);
    await open(tester, start: DateTime.utc(2026, 5, 1, 11, 30));
    // A new dialog replaces the old one in the same tree position.
    await tester.pumpAndSettle();
    expect(wheel(tester).showDayOfWeek, isFalse);
  });
}
