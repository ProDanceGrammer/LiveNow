import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/growth_rules.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/dialog_stack.dart';
import 'package:livenow/ui/providers.dart';
import 'package:livenow/ui/widgets/action_editor.dart';
import 'package:livenow/ui/widgets/quick_time_edit_dialog.dart';

// Europe/Istanbul is UTC+3 all year, so 15:00Z reads 18:00.
const _hourJson = '[{"n":1,"u":"hours"}]';

void main() {
  setUpAll(initPostponeTimeZoneData);

  late AppDatabase db;
  late ProviderContainer seed;

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 250)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  void setup(WidgetTester tester) {
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(resetStackedDialogsForTest);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    seed = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(seed.dispose);
  }

  Future<void> open(WidgetTester tester, {ActionRow? existing}) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    ActionEditorDialog.show(context, existing: existing),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
  }

  Future<void> teardown(WidgetTester tester) async {
    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Future<ActionRow> seedTimed(WidgetTester tester) async =>
      (await tester.runAsync(() async {
        final id = await seed
            .read(actionServiceProvider)
            .createAction(
              name: 'Walk',
              startAt: DateTime.utc(2030, 5, 6, 15),
              endAt: DateTime.utc(2030, 5, 6, 15, 5),
            );
        return (db.select(db.actionsTable)..where((t) => t.id.equals(id)))
            .getSingle();
      }))!;

  Future<List<ActionRow>> rows(WidgetTester tester) async =>
      (await tester.runAsync(() => db.select(db.actionsTable).get()))!;

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text('Save'));
    await tester.pump();
    await settle(tester);
    await settle(tester);
  }

  String whenText(WidgetTester tester) => tester
      .widget<Text>(
        find.descendant(
          of: find.byKey(const ValueKey('editor-when')),
          matching: find.byType(Text),
        ),
      )
      .data!;

  testWidgets('the When line shows the schedule and opens the two-row dialog; '
      'the result only updates the form until Save', (tester) async {
    setup(tester);
    await open(tester, existing: await seedTimed(tester));
    expect(whenText(tester), 'When: 06-05-2030 18:00-18:05 (5 min)');
    expect(find.text('Start'), findsNothing); // the old Start / End fields
    expect(find.textContaining('Duration: '), findsNothing);

    await tester.tap(find.byKey(const ValueKey('editor-when')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(QuickTimeEditDialog), findsOneWidget);
    expect(find.byKey(const ValueKey('time-start-minute')), findsOneWidget);
    expect(find.byKey(const ValueKey('time-end-minute')), findsOneWidget);
    // Ctrl+Up on the Start minutes: +1 minute; the end follows.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(QuickTimeEditDialog), findsNothing);
    expect(whenText(tester), 'When: 06-05-2030 18:01-18:06 (5 min)');

    // Nothing is written yet ...
    expect((await rows(tester)).single.startAt, contains('15:00'));
    // ... Save writes it.
    await save(tester);
    expect((await rows(tester)).single.startAt, contains('15:01'));
    await teardown(tester);
  });

  testWidgets('x clears the schedule', (tester) async {
    setup(tester);
    await open(tester, existing: await seedTimed(tester));
    await tester.tap(find.byKey(const ValueKey('editor-when-clear')));
    await tester.pump();
    expect(whenText(tester), 'When: not set');
    expect(find.byKey(const ValueKey('editor-when-clear')), findsNothing);
    await teardown(tester);
  });

  testWidgets('the bell mutes the action and the choice is saved', (
    tester,
  ) async {
    setup(tester);
    await open(tester, existing: await seedTimed(tester));
    expect(find.byIcon(Icons.notifications_none_rounded), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('notifications-bell')));
    await tester.pump();
    expect(find.byIcon(Icons.notifications_off_outlined), findsOneWidget);
    expect(find.byIcon(Icons.notifications_none_rounded), findsNothing);

    await save(tester);
    expect((await rows(tester)).single.notificationsOff, isTrue);
    await teardown(tester);
  });

  testWidgets('"+ Add..." adds "1 hour"; entries are listed sorted with an x '
      'to remove them', (tester) async {
    setup(tester);
    await open(tester, existing: await seedTimed(tester));

    Future<void> add(String number, String unit, {bool menuOpen = false}) async {
      if (!menuOpen) {
        await tester.tap(find.byKey(const ValueKey('notifications-menu')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
      }
      await tester.tap(find.text('+ Add…'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.enterText(
        find.byKey(const ValueKey('notification-add-number')),
        number,
      );
      await tester.tap(find.byKey(const ValueKey('notification-add-unit')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text(unit).last);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('notification-add-ok')));
      await tester.pump(const Duration(milliseconds: 400));
    }

    // With no entries the menu holds only "+ Add...".
    await tester.tap(find.byKey(const ValueKey('notifications-menu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('+ Add…'), findsOneWidget);
    expect(find.textContaining('before'), findsNothing);

    await add('1', 'hours', menuOpen: true);
    await add('1', 'weeks');
    await add('5', 'minutes');
    expect(find.text('Notifications (3)'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('notifications-menu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    final labels = ['5 minutes', '1 hour', '1 week'];
    for (final l in labels) {
      expect(find.text(l), findsOneWidget, reason: l);
    }
    // Sorted by length, top to bottom.
    final ys = [for (final l in labels) tester.getTopLeft(find.text(l)).dy];
    expect(ys, [...ys]..sort());
    // x removes the entry (and closes the menu).
    await tester.tap(find.byKey(const ValueKey('notification-remove-1weeks')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Notifications (2)'), findsOneWidget);

    await save(tester);
    expect(
      (await rows(tester)).single.notifications,
      '[{"n":5,"u":"minutes"},{"n":1,"u":"hours"}]',
    );
    await teardown(tester);
  });

  testWidgets('an invalid number is refused in the add dialog', (tester) async {
    setup(tester);
    await open(tester, existing: await seedTimed(tester));
    await tester.tap(find.byKey(const ValueKey('notifications-menu')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.text('+ Add…'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.tap(find.byKey(const ValueKey('notification-add-ok')));
    await tester.pump();
    expect(find.textContaining('whole number'), findsOneWidget);
    expect(find.byKey(const ValueKey('notification-add-number')), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Notifications'), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('the growth-direction search dialog has a pinned "+ New growth '
      'direction…" row and the picker no longer has a New… button', (
    tester,
  ) async {
    setup(tester);
    await open(tester);
    expect(find.text('New…'), findsNothing);
    await tester.tap(find.widgetWithText(TextButton, 'Add…'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('metric-picker-new')), findsOneWidget);
    expect(find.text('+ New growth direction…'), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pump(const Duration(milliseconds: 400));
    await teardown(tester);
  });

  testWidgets('Use from template keeps a typed name and fills the rest '
      '(directions, notifications) from the template', (tester) async {
    setup(tester);
    late String metricId;
    await tester.runAsync(() async {
      metricId = await seed
          .read(metricServiceProvider)
          .saveMetric(
            name: 'Stay healthy',
            kind: MetricKind.count,
            window: MetricWindow.week,
          );
      await db
          .into(db.actionTemplatesTable)
          .insert(
            ActionTemplatesTableCompanion.insert(
              id: 'tpl',
              name: 'Dentist visit',
              payload: jsonEncode({
                'name': 'Dentist visit',
                'estimatedMinutes': 30,
                'metricIds': [metricId],
                'notifications': _hourJson,
              }),
            ),
          );
    });
    await open(tester);
    expect(find.byKey(const ValueKey('editor-use-template')), findsOneWidget);
    await tester.enterText(find.byType(TextFormField).first, 'My own name');
    await tester.tap(find.byKey(const ValueKey('editor-use-template')));
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    await tester.tap(find.text('Dentist visit').last);
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);

    expect(find.widgetWithText(TextFormField, 'My own name'), findsOneWidget);
    expect(find.widgetWithText(InputChip, 'Stay healthy'), findsOneWidget);
    expect(find.text('Notifications (1)'), findsOneWidget);
    expect(find.textContaining('(30 min)'), findsOneWidget);

    await save(tester);
    final saved = (await rows(tester)).single;
    expect(saved.name, 'My own name');
    expect(saved.notifications, _hourJson);
    final links = (await tester.runAsync(
      () => db.select(db.actionMetricsTable).get(),
    ))!;
    expect(links.map((l) => l.metricId), [metricId]);
    await teardown(tester);
  });

  testWidgets('Use from template with an empty name takes the template name; '
      'an existing action has no such link', (tester) async {
    setup(tester);
    await tester.runAsync(
      () => db
          .into(db.actionTemplatesTable)
          .insert(
            ActionTemplatesTableCompanion.insert(
              id: 'tpl',
              name: 'Dentist visit',
              payload: jsonEncode({'name': 'Dentist visit'}),
            ),
          ),
    );
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('editor-use-template')));
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    await tester.tap(find.text('Dentist visit').last);
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.widgetWithText(TextFormField, 'Dentist visit'), findsOneWidget);
    await teardown(tester);

    setup(tester);
    await open(tester, existing: await seedTimed(tester));
    expect(find.byKey(const ValueKey('editor-use-template')), findsNothing);
    await teardown(tester);
  });
}
