import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/core/ids.dart';
import 'package:livenow/core/local_time.dart';
import 'package:livenow/core/time_codec.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/data/queries.dart';
import 'package:livenow/domain/person_mentions.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/providers.dart';
import 'package:livenow/ui/views/all_actions_view.dart';
import 'package:livenow/ui/views/calendar_view.dart';
import 'package:livenow/ui/widgets/action_card.dart';
import 'package:livenow/ui/widgets/action_name_text.dart';

void main() {
  setUpAll(initPostponeTimeZoneData);

  group('actionNameSpans', () {
    const people = [PersonRef('m', 'Mom'), PersonRef('o', 'Aunt Olga')];

    test('splits the name into plain and link spans without changing text', () {
      final tapped = <String>[];
      final spans = actionNameSpans(
        'Call +Mom and +Aunt Olga today',
        people,
        onTapPerson: tapped.add,
      );
      final texts = [for (final s in spans) (s as TextSpan).text];
      expect(texts, ['Call ', '+Mom', ' and ', '+Aunt Olga', ' today']);
      expect(texts.join(), 'Call +Mom and +Aunt Olga today');
      final links = spans.where((s) => (s as TextSpan).recognizer != null);
      expect(links.length, 2);
      for (final l in links) {
        final r = (l as TextSpan).recognizer! as TapGestureRecognizer;
        r.onTap!();
        r.dispose();
      }
      expect(tapped, ['m', 'o']);
    });

    test('a name without a known mention is one plain span', () {
      final spans = actionNameSpans(
        'Call +Dad',
        people,
        onTapPerson: (_) {},
      );
      expect(spans.length, 1);
      expect((spans.single as TextSpan).recognizer, isNull);
    });
  });

  late AppDatabase db;
  late ProviderContainer container;

  Future<void> seedMom(WidgetTester tester) async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() async {
      final now = dateTimeToDb(DateTime.now().toUtc())!;
      await db
          .into(db.peopleTable)
          .insert(
            PeopleTableCompanion.insert(
              id: newId(),
              name: 'Mom',
              createdAt: now,
              updatedAt: now,
            ),
          );
    });
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 60)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// The centre of [link] inside the paragraph under [within] that holds it.
  Offset linkCenter(WidgetTester tester, Finder within, String link) {
    final rich = find.descendant(
      of: within,
      matching: find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText().contains(link),
      ),
    );
    final para = tester.renderObject<RenderParagraph>(rich.first);
    final at = para.text.toPlainText().indexOf(link);
    final boxes = para.getBoxesForSelection(
      TextSelection(baseOffset: at, extentOffset: at + link.length),
    );
    return para.localToGlobal(boxes.first.toRect().center);
  }

  Future<void> unmount(WidgetTester tester) async {
    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  testWidgets('All list: +Mom opens the person, elsewhere the action', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await seedMom(tester);
    late String id;
    await tester.runAsync(() async {
      id = await ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      ).read(actionServiceProvider).createAction(name: 'Call +Mom today');
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: const MaterialApp(home: Scaffold(body: AllActionsView())),
      ),
    );
    await settle(tester);
    final tile = find.byKey(ValueKey('all-tile-$id'));

    await tester.tapAt(linkCenter(tester, tile, '+Mom'));
    await settle(tester);
    expect(find.byKey(const ValueKey('person-dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('action-editor-dialog')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('person-cancel')));
    await settle(tester);

    await tester.tapAt(linkCenter(tester, tile, 'today'));
    await settle(tester);
    expect(find.byKey(const ValueKey('action-editor-dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('person-dialog')), findsNothing);
    // The editor shows the linked people under the Name field.
    expect(find.byKey(const ValueKey('name-mentions')), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('Current card: +Mom opens the person, elsewhere the action', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await seedMom(tester);
    late ActionListItem item;
    await tester.runAsync(() async {
      final id = await ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      ).read(actionServiceProvider).createAction(name: 'Call +Mom today');
      item = ActionListItem.fromRow(
        await (db.select(
          db.actionsTable,
        )..where((t) => t.id.equals(id))).getSingle(),
      );
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          home: Scaffold(body: ActionCard(action: item)),
        ),
      ),
    );
    await settle(tester);
    final card = find.byType(ActionCard);

    await tester.tapAt(linkCenter(tester, card, '+Mom'));
    await settle(tester);
    expect(find.byKey(const ValueKey('person-dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('action-editor-dialog')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('person-cancel')));
    await settle(tester);

    await tester.tapAt(linkCenter(tester, card, 'today'));
    await settle(tester);
    expect(find.byKey(const ValueKey('action-editor-dialog')), findsOneWidget);
    await unmount(tester);
  });

  group('calendar block', () {
    DateTime at(int hour) => DateTime.fromMillisecondsSinceEpoch(
      localDayStart(DateTime.now().toUtc()).millisecondsSinceEpoch +
          Duration(hours: hour).inMilliseconds,
      isUtc: true,
    );

    Future<String> pumpCalendar(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1400, 1700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await seedMom(tester);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            calendarVisibleHoursProvider.overrideWith((ref) => 24),
          ],
          child: const MaterialApp(home: Scaffold(body: CalendarView())),
        ),
      );
      container = ProviderScope.containerOf(
        tester.element(find.byType(CalendarView)),
      );
      final id = (await tester.runAsync(
        () => container
            .read(actionServiceProvider)
            .createAction(
              name: 'Call +Mom today',
              startAt: at(10),
              endAt: at(12),
            ),
      ))!;
      await tester.tap(find.byTooltip('3 days'));
      await settle(tester);
      return id;
    }

    Future<ActionRow> row(WidgetTester tester, String id) async =>
        (await tester.runAsync(
          () => (db.select(
            db.actionsTable,
          )..where((t) => t.id.equals(id))).getSingle(),
        ))!;

    testWidgets('a tap on +Mom opens the person', (tester) async {
      final id = await pumpCalendar(tester);
      final block = find.byKey(ValueKey('event-$id'));
      final g = await tester.startGesture(
        linkCenter(tester, block, '+Mom'),
        kind: PointerDeviceKind.mouse,
      );
      await g.up();
      await settle(tester);
      expect(find.byKey(const ValueKey('person-dialog')), findsOneWidget);
      expect(find.byKey(const ValueKey('action-editor-dialog')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('person-cancel')));
      await unmount(tester);
    });

    testWidgets('a double-click elsewhere on the block opens the action', (
      tester,
    ) async {
      final id = await pumpCalendar(tester);
      final block = find.byKey(ValueKey('event-$id'));
      final p = tester.getTopLeft(block) + const Offset(20, 40);
      await tester.tapAt(p, kind: PointerDeviceKind.mouse);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(p, kind: PointerDeviceKind.mouse);
      await settle(tester);
      expect(
        find.byKey(const ValueKey('action-editor-dialog')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('person-dialog')), findsNothing);
      await unmount(tester);
    });

    testWidgets('a mouse drag starting on +Mom still moves the block', (
      tester,
    ) async {
      final id = await pumpCalendar(tester);
      final before = (await row(tester, id)).startAt;
      final block = find.byKey(ValueKey('event-$id'));
      final g = await tester.startGesture(
        linkCenter(tester, block, '+Mom'),
        kind: PointerDeviceKind.mouse,
      );
      await g.moveBy(const Offset(0, 1));
      await tester.pump();
      await g.moveBy(const Offset(0, 60));
      await tester.pump();
      await tester.runAsync(() async {
        await g.up();
        await Future<void>.delayed(const Duration(milliseconds: 250));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect((await row(tester, id)).startAt, isNot(before));
      expect(find.byKey(const ValueKey('person-dialog')), findsNothing);
      await unmount(tester);
    });
  });
}
