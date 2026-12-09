import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/providers.dart';
import 'package:livenow/ui/widgets/action_picker_dialog.dart';

/// The action picker's compact date filter (`pick-dates`).
void main() {
  setUpAll(initPostponeTimeZoneData);

  late AppDatabase db;

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
    await tester.runAsync(() => db.close());
  }

  Future<void> mount(WidgetTester tester, {required bool wide}) async {
    tester.view.physicalSize = wide ? const Size(1400, 900) : const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final now = DateTime.now().toUtc();
    await tester.runAsync(() async {
      final c = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      final s = c.read(actionServiceProvider);
      Future<void> add(String name, DateTime? at) => s.createAction(
        name: name,
        startAt: at,
        endAt: at?.add(const Duration(minutes: 30)),
      );
      await add('Today Alpha', now.add(const Duration(minutes: 1)));
      await add('Yesterday Alpha', now.subtract(const Duration(hours: 24)));
      await add('Old Beta', now.subtract(const Duration(days: 100)));
      await add('Undated Alpha', null);
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: const MaterialApp(home: Scaffold(body: ActionPickerDialog())),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> choose(WidgetTester tester, String name) async {
    await tester.tap(find.byKey(const ValueKey('pick-dates')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('pick-dates-$name')));
    await tester.pumpAndSettle();
  }

  for (final wide in [true, false]) {
    final tag = wide ? 'desktop' : 'phone';

    testWidgets('preset hides out-of-range, clear restores ($tag)', (tester) async {
      await mount(tester, wide: wide);
      expect(find.text('Any date'), findsOneWidget);
      expect(find.text('Old Beta'), findsOneWidget);
      expect(find.text('Undated Alpha'), findsOneWidget);

      await choose(tester, 'today');
      expect(find.text('Today Alpha'), findsOneWidget);
      expect(find.text('Yesterday Alpha'), findsNothing);
      expect(find.text('Old Beta'), findsNothing);
      expect(find.text('Undated Alpha'), findsNothing);

      await choose(tester, 'yesterday');
      expect(find.text('Yesterday Alpha'), findsOneWidget);
      expect(find.text('Today Alpha'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('pick-dates-clear')));
      await tester.pumpAndSettle();
      expect(find.text('Any date'), findsOneWidget);
      expect(find.text('Old Beta'), findsOneWidget);
      expect(find.text('Undated Alpha'), findsOneWidget);
      expect(find.byKey(const ValueKey('pick-dates-clear')), findsNothing);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });

    testWidgets('search combines with the range ($tag)', (tester) async {
      await mount(tester, wide: wide);
      await choose(tester, 'thisWeek');
      await tester.enterText(find.byType(TextField), 'today');
      await tester.pumpAndSettle();
      expect(find.text('Today Alpha'), findsOneWidget);
      expect(find.text('Yesterday Alpha'), findsNothing);
      expect(find.text('Old Beta'), findsNothing);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });
  }
}
