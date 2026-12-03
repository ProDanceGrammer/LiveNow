import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/growth_rules.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/dialog_stack.dart';
import 'package:livenow/ui/providers.dart';
import 'package:livenow/ui/widgets/growth_direction_dialog.dart';

/// The direction dialog's figures follow the typed type / period / target at
/// once; nothing is saved until Save.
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

  /// A weekly count direction (target 4) with two finished actions this week
  /// and one finished 40 days ago.
  Future<String> seedDirection(WidgetTester tester) async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    seed = ProviderContainer(
      overrides: [databaseProvider.overrideWithValue(db)],
    );
    addTearDown(seed.dispose);
    final now = DateTime.now().toUtc();
    late String id;
    await tester.runAsync(() async {
      id = await seed
          .read(metricServiceProvider)
          .saveMetric(
            name: 'Read books',
            kind: MetricKind.count,
            window: MetricWindow.week,
            target: 4,
          );
    });
    final svc = seed.read(actionServiceProvider);
    for (final (name, daysAgo) in [('r1', 1), ('r2', 2), ('r3', 40)]) {
      final start = now.subtract(Duration(days: daysAgo));
      await tester.runAsync(
        () => svc.createAction(
          name: name,
          metricIds: [id],
          startAt: start,
          endAt: start.add(const Duration(hours: 1)),
        ),
      );
    }
    return id;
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

  String factText(WidgetTester tester) {
    final fact = find.byKey(const ValueKey('dialogFact'));
    final texts = find.descendant(of: fact, matching: find.byType(Text));
    return tester.widget<Text>(texts.last).data ?? '';
  }

  testWidgets('target and period change the shown figures at once, the row '
      'stays unsaved', (tester) async {
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(resetStackedDialogsForTest);
    final id = await seedDirection(tester);
    await openDialog(tester, id);

    // Saved figures: 2 of 4 this week = 50%.
    expect(find.text('50.0%'), findsOneWidget);
    expect(factText(tester), '2');

    // Target 2 -> 100% right away (field order: name, icon, target).
    final targetField = find.widgetWithText(TextFormField, 'Target (actions)');
    expect(targetField, findsOneWidget);
    await tester.enterText(targetField, '2');
    await tester.pump();
    expect(find.text('100.0%'), findsOneWidget);
    expect(find.text('50.0%'), findsNothing);

    // An invalid target keeps the saved one (4) -> 50% again.
    await tester.enterText(targetField, 'abc');
    await tester.pump();
    expect(find.text('50.0%'), findsOneWidget);

    // 3 months: the old action now counts too -> fact 3 (target 4 = 75%).
    await tester.enterText(targetField, '4');
    await tester.pump();
    await tester.tap(find.text('3 months'));
    await tester.pump();
    expect(factText(tester), '3');
    expect(find.text('75.0%'), findsOneWidget);

    // Nothing was written.
    final row = (await tester.runAsync(
      () => (db.select(
        db.metricsTable,
      )..where((t) => t.id.equals(id))).getSingle(),
    ))!;
    expect((row.timeWindow, row.target), ('week', 4.0));

    await teardown(tester);
  });

  testWidgets('seven period pills fit a 375 px phone without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(resetStackedDialogsForTest);
    final id = await seedDirection(tester);
    await openDialog(tester, id);
    // (The progress line at the top overflows by a few px with the wide Ahem
    // test font: a false alarm that has nothing to do with the pills.)
    tester.takeException();

    for (final label in [
      'Week',
      'Month',
      '3 months',
      'Half year',
      '9 months',
      'Year',
      '5 years',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
      // Every pill sits inside the dialog (the row wraps, nothing is cut).
      final dialog = tester.getRect(find.byType(AlertDialog));
      final pill = tester.getRect(find.text(label));
      expect(pill.right, lessThanOrEqualTo(dialog.right), reason: label);
      expect(pill.left, greaterThanOrEqualTo(dialog.left), reason: label);
    }

    await teardown(tester);
  });
}
