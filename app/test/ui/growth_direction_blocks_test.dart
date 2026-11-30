import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/growth_rules.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/dialog_stack.dart';
import 'package:livenow/ui/providers.dart';
import 'package:livenow/ui/widgets/action_editor.dart';
import 'package:livenow/ui/widgets/growth_direction_dialog.dart';
import 'package:livenow/ui/widgets/param_icons.dart';
import 'package:livenow/ui/widgets/section_block.dart';

/// The growth direction dialog layout: three blocks, Depends on | Leads to
/// side by side with the + at the right of each title, and the linked actions
/// as a list sorted by distance from now.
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

  Future<void> openDialog(WidgetTester tester, String metricId) async {
    final m = (await tester.runAsync(
      () => (db.select(
        db.metricsTable,
      )..where((t) => t.id.equals(metricId))).getSingle(),
    ))!;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => GrowthDirectionDialog.show(
                  context,
                  existing: GrowthMetric.fromRow(m),
                ),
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
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('three blocks, two columns with + at the right of the titles, '
      'linked actions sorted by distance', (tester) async {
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

    final now = DateTime.now().toUtc();
    late String metricId;
    await tester.runAsync(() async {
      metricId = await seed
          .read(metricServiceProvider)
          .saveMetric(
            name: 'Stay fit',
            kind: MetricKind.count,
            window: MetricWindow.week,
          );
      final svc = seed.read(actionServiceProvider);
      Future<void> make(String name, Duration? offset) => svc.createAction(
        name: name,
        metricIds: [metricId],
        startAt: offset == null ? null : now.add(offset),
        endAt: offset == null
            ? null
            : now.add(offset + const Duration(hours: 1)),
      );
      await make('Far future', const Duration(days: 5));
      await make('No time', null);
      await make('Near past', const Duration(hours: -2));
      await make('Mid future', const Duration(days: 1));
      await make('Far past', const Duration(days: -3));
    });
    await openDialog(tester, metricId);

    // Two blocks: the settings and the relations. The linked actions are a
    // list of their own to the right (like a category's transactions).
    expect(find.byType(SectionBlock), findsNWidgets(2));
    final dialog = tester.getSize(find.byType(AlertDialog));
    expect(dialog.width, greaterThanOrEqualTo(720));

    // The direction has linked actions, so "Depends on" is hidden (they ARE
    // what it depends on); "Leads to" stays, with its + at the right of the
    // title.
    expect(find.text('Depends on'), findsNothing);
    final leads = tester.getRect(find.text('Leads to'));
    final plus = find.byTooltip('Add…');
    expect(plus, findsOneWidget);
    expect(tester.getRect(plus).left, greaterThanOrEqualTo(leads.right));
    // The create row lives in the search dialog, not beside the + any more.
    expect(find.byKey(const ValueKey('metric-picker-new')), findsNothing);
    expect(find.text('Add…'), findsNothing); // no text button below the chips

    // Linked actions: a list to the RIGHT of the settings, at the same height.
    expect(find.text('Linked actions (5)'), findsOneWidget);
    final panelLeft = tester.getTopLeft(find.text('Linked actions (5)')).dx;
    expect(panelLeft, greaterThan(tester.getRect(find.text('Leads to')).right));
    // Pure distance from now, no-time last.
    final names = [
      'Near past',
      'Mid future',
      'Far past',
      'Far future',
      'No time',
    ];
    final ys = [for (final n in names) tester.getTopLeft(find.text(n)).dy];
    final sortedYs = [...ys]..sort();
    expect(ys, sortedYs);
    expect(find.text('No time'), findsOneWidget);
    // Rows show a short schedule such as "03-10-2026 13:00 → 14:00".
    expect(
      find.descendant(
        of: find
            .ancestor(of: find.text('Near past'), matching: find.byType(InkWell))
            .first,
        matching: find.textContaining(RegExp(r'\d\d-\d\d-\d{4} \d\d:\d\d')),
      ),
      findsOneWidget,
    );

    // Tap opens the action's editor on top.
    await tester.tap(find.text('Mid future'));
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(find.byType(ActionEditorDialog), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('link with +, unlink with x, info row shows five icons', (
    tester,
  ) async {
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

    late String metricId, actionId;
    await tester.runAsync(() async {
      metricId = await seed
          .read(metricServiceProvider)
          .saveMetric(
            name: 'Stay fit',
            kind: MetricKind.count,
            window: MetricWindow.week,
          );
      actionId = await seed
          .read(actionServiceProvider)
          .createAction(name: 'Go running');
    });
    await openDialog(tester, metricId);

    // Info row (count direction): five icons with tooltips, numbers as text.
    for (final t in [
      'Weight',
      'Level',
      'Progress',
      'Urgency to Keep in Balance',
      'Fact: reached so far',
    ]) {
      expect(find.byTooltip(t), findsWidgets, reason: t);
    }
    expect(find.byType(ParamIcon), findsNWidgets(5));
    expect(find.byKey(const ValueKey('dialogProgressBar')), findsOneWidget);
    expect(find.text('0.0%'), findsOneWidget);

    expect(find.text('Linked actions (0)'), findsOneWidget);
    await tester.tap(find.byTooltip('Link an action'));
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    await tester.tap(find.widgetWithText(ListTile, 'Go running'));
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(find.text('Linked actions (1)'), findsOneWidget);
    expect(find.byKey(ValueKey('linked-action-$actionId')), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('unlink-action-$actionId')));
    await tester.pump(const Duration(milliseconds: 100));
    await settle(tester);
    expect(find.text('Linked actions (0)'), findsOneWidget);
    expect(find.byKey(ValueKey('linked-action-$actionId')), findsNothing);
    await teardown(tester);
  });

  Future<String> seedMetric(
    WidgetTester tester,
    MetricKind kind, {
    bool doneAction = false,
  }) async {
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
    late String metricId;
    await tester.runAsync(() async {
      metricId = await seed
          .read(metricServiceProvider)
          .saveMetric(name: 'Stay fit', kind: kind, window: MetricWindow.week);
      if (doneAction) {
        final now = DateTime.now().toUtc();
        await seed
            .read(actionServiceProvider)
            .createAction(
              name: 'Swim',
              metricIds: [metricId],
              startAt: now.subtract(const Duration(hours: 4)),
              endAt: now.subtract(const Duration(hours: 2, minutes: 30)),
            );
      }
    });
    return metricId;
  }

  testWidgets('info row order and a done linked action changes the fact '
      '(count)', (tester) async {
    final id = await seedMetric(tester, MetricKind.count, doneAction: true);
    await openDialog(tester, id);
    final x = [
      for (final t in [
        'Progress',
        'Level',
        'Weight',
        'Urgency to Keep in Balance',
        'Fact: reached so far',
      ])
        tester.getTopLeft(find.byTooltip(t).first).dx,
    ];
    expect([...x]..sort(), x);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('dialogFact')),
        matching: find.text('1'),
      ),
      findsOneWidget,
    );
    await teardown(tester);
  });

  testWidgets('hours direction shows the fact in hours', (tester) async {
    final id = await seedMetric(tester, MetricKind.hours, doneAction: true);
    await openDialog(tester, id);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('dialogFact')),
        matching: find.text('1.5 h'),
      ),
      findsOneWidget,
    );
    await teardown(tester);
  });

  testWidgets('boolean direction shows four icons and no fact', (tester) async {
    final id = await seedMetric(tester, MetricKind.boolean);
    await openDialog(tester, id);
    expect(find.byType(ParamIcon), findsNWidgets(4));
    expect(find.byKey(const ValueKey('dialogFact')), findsNothing);
    expect(find.byTooltip('Fact: reached so far'), findsNothing);
    await teardown(tester);
  });

  testWidgets('on a narrower window the linked actions sit BELOW the settings', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(resetStackedDialogsForTest);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    seed = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(seed.dispose);
    late String metricId;
    await tester.runAsync(() async {
      metricId = await seed
          .read(metricServiceProvider)
          .saveMetric(
            name: 'Stay fit',
            kind: MetricKind.count,
            window: MetricWindow.week,
          );
      await seed
          .read(actionServiceProvider)
          .createAction(name: 'Only one', metricIds: [metricId]);
    });
    await openDialog(tester, metricId);
    expect(find.text('Linked actions (1)'), findsOneWidget);
    final leads = tester.getRect(find.text('Leads to'));
    final panel = tester.getRect(find.text('Linked actions (1)'));
    expect(panel.top, greaterThan(leads.bottom));
    expect(find.byKey(const ValueKey('direction-new-action')), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('a new direction has no linked actions panel', (tester) async {
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(resetStackedDialogsForTest);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => GrowthDirectionDialog.show(context),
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
    expect(find.textContaining('Linked actions'), findsNothing);

    // Without linked actions both lists are there, each with a "New" button.
    expect(find.text('Depends on'), findsOneWidget);
    expect(find.text('Leads to'), findsOneWidget);
    expect(find.byKey(const ValueKey('metric-picker-new')), findsNothing);

    // "+" in Depends on opens the search dialog; its pinned "+ New growth
    // direction…" row opens a direction dialog on top, saving it adds the new
    // direction to that list.
    await tester.tap(find.byTooltip('Add…').first);
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('metric-picker-new')));
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(find.byType(AlertDialog), findsNWidgets(3));
    await tester.enterText(
      find
          .descendant(
        of: find.byType(AlertDialog).last,
        matching: find.byType(TextFormField),
      ).first,
      'Brand new',
    );
    await tester.tap(find.text('Save').last);
    for (var i = 0; i < 4; i++) {
      await settle(tester);
    }
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.widgetWithText(InputChip, 'Brand new'), findsOneWidget);
    await teardown(tester);
  });
}
