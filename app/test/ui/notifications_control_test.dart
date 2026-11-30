import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/domain/notification_rules.dart';
import 'package:livenow/ui/dialog_stack.dart';
import 'package:livenow/ui/widgets/notifications_control.dart';

void main() {
  testWidgets('menu: + Add... opens the dialog and adds a sorted entry', (
    tester,
  ) async {
    addTearDown(resetStackedDialogsForTest);
    var entries = <NotificationEntry>[];
    var muted = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => NotificationsControl(
              entries: entries,
              muted: muted,
              onEntriesChanged: (v) => setState(() => entries = v),
              onMutedChanged: (v) => setState(() => muted = v),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('notifications-menu')));
    await tester.pumpAndSettle();
    expect(find.text('+ Add…'), findsOneWidget);
    await tester.tap(find.text('+ Add…'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notification-add-number')), findsOneWidget);

    // An empty number is refused.
    await tester.tap(find.byKey(const ValueKey('notification-add-ok')));
    await tester.pumpAndSettle();
    expect(find.textContaining('whole number'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('notification-add-number')),
      '1',
    );
    await tester.tap(find.byKey(const ValueKey('notification-add-unit')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('hours').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('notification-add-ok')));
    await tester.pumpAndSettle();
    expect(entries.single.label, '1 hour');
    expect(find.text('Notifications (1)'), findsOneWidget);

    // Open again: the entry is listed, x removes it.
    await tester.tap(find.byKey(const ValueKey('notifications-menu')));
    await tester.pumpAndSettle();
    expect(find.text('1 hour'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('notification-remove-1hours')));
    await tester.pumpAndSettle();
    expect(entries, isEmpty);
  });

  testWidgets('the bell flips the mute flag and its icon', (tester) async {
    var muted = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => NotificationsControl(
              entries: const [],
              muted: muted,
              onEntriesChanged: (_) {},
              onMutedChanged: (v) => setState(() => muted = v),
            ),
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.notifications_none_rounded), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('notifications-bell')));
    await tester.pump();
    expect(muted, isTrue);
    expect(find.byIcon(Icons.notifications_off_outlined), findsOneWidget);
  });
}
