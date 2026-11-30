import 'package:appflowy_editor/appflowy_editor.dart'
    show AppFlowyEditor, TextTransaction;
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:livenow/core/settings.dart';
import 'package:livenow/data/database.dart';
import 'package:livenow/domain/postpone_rules.dart';
import 'package:livenow/ui/providers.dart';
import 'package:livenow/ui/widgets/action_editor.dart';
import 'package:livenow/ui/widgets/notes_editor.dart';

const _json1 =
    '{"document":{"type":"page","children":[{"type":"paragraph","data":{"delta":[{"insert":"Hi"}]}}]}}';
const _json2 =
    '{"document":{"type":"page","children":[{"type":"paragraph","data":{"delta":[{"insert":"Bye"}]}}]}}';

void main() {
  late AppDatabase db;

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
  }

  void setup(WidgetTester tester) {
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
  }

  Future<ActionRow> seed(WidgetTester tester, {String? notes}) async {
    return (await tester.runAsync(() async {
      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      final id = await container
          .read(actionServiceProvider)
          .createAction(name: 'Task', notes: notes);
      return (db.select(
        db.actionsTable,
      )..where((t) => t.id.equals(id))).getSingle();
    }))!;
  }

  Future<void> open(
    WidgetTester tester, {
    ActionRow? existing,
    DateTime? start,
    DateTime? end,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => ActionEditorDialog.show(
                context,
                existing: existing,
                initialStart: start,
                initialEnd: end,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
  }

  Future<ActionRow> reload(WidgetTester tester) async =>
      (await tester.runAsync(() => db.select(db.actionsTable).getSingle()))!;

  Future<void> waitForWrite(WidgetTester tester) async {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text('Save'));
    await waitForWrite(tester);
  }

  Future<void> teardown(WidgetTester tester) async {
    await settle(tester);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 1));
  }

  NotesEditor editor(WidgetTester tester) =>
      tester.widget<NotesEditor>(find.byType(NotesEditor));

  Future<void> expandNotes(WidgetTester tester) async {
    await tester.tap(find.text('Notes'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  ExpansionTile notesTile(WidgetTester tester) =>
      tester.widget<ExpansionTile>(find.widgetWithText(ExpansionTile, 'Notes'));

  NotesEditorState notesState(WidgetTester tester) =>
      tester.state<NotesEditorState>(find.byType(NotesEditor));

  String notesText(WidgetTester tester) =>
      notesState(tester).editorState.document.root.children
          .map((n) => n.delta?.toPlainText() ?? '')
          .join('\n');

  Future<void> typeIntoNotes(WidgetTester tester, String text) async {
    final s = notesState(tester).editorState;
    final node = s.document.root.children.first;
    await s.apply(s.transaction..insertText(node, 0, text));
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('editing passes the stored notes to the editor', (tester) async {
    setup(tester);
    final row = await seed(tester, notes: _json1);
    await open(tester, existing: row);
    expect(editor(tester).initialJson, _json1);
    expect(find.text('Notes'), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('What is done lists everything since the previous same action', (
    tester,
  ) async {
    setup(tester);
    initPostponeTimeZoneData();
    final loc = tz.getLocation(AppSettings.timeZoneName);
    // "Friday" 10:00 UTC, ten days back; the Monday Daily is 72 h later.
    final n = DateTime.now().toUtc().subtract(const Duration(days: 10));
    final fri = DateTime.utc(n.year, n.month, n.day, 10);
    DateTime at(int hours, [int minutes = 0]) =>
        fri.add(Duration(hours: hours, minutes: minutes));
    final sun = tz.TZDateTime.from(at(48), loc);
    final sunMidnight = tz.TZDateTime(loc, sun.year, sun.month, sun.day).toUtc();

    late String mondayId;
    late List<String> expected;
    await tester.runAsync(() async {
      final c = ProviderContainer(
        overrides: [databaseProvider.overrideWithValue(db)],
      );
      final svc = c.read(actionServiceProvider);
      Future<String> make(
        String name,
        DateTime start, {
        DateTime? end,
        bool allDay = false,
        String? blocks,
      }) async {
        final id = await svc.createAction(
          name: name,
          startAt: start,
          endAt: end,
          isAllDay: allDay,
        );
        if (blocks != null) {
          await (db.update(db.actionsTable)..where((t) => t.id.equals(id)))
              .write(ActionsTableCompanion(resultNote: Value(blocks)));
        }
        return id;
      }

      await make('Daily call', at(0), end: at(1), blocks: 'KBT');
      final fix = await make('[KBT:CS-1] Fix bug', at(28), end: at(29));
      final deploy = await make('[KBT] Deploy', sunMidnight, allDay: true);
      final review = await make(
        '[KBT:CS-2] Review',
        at(0, 30),
        end: at(2),
      );
      await make('daily CALL', at(5), end: at(6), blocks: 'Other');
      mondayId = await make('Daily call', at(72), end: at(73), blocks: 'kbt');
      expected = [fix, deploy, review];
    });
    final row = (await tester.runAsync(
      () => (db.select(
        db.actionsTable,
      )..where((t) => t.id.equals(mondayId))).getSingle(),
    ))!;

    await open(tester, existing: row);
    await expandNotes(tester);
    await tester.tap(find.byKey(const ValueKey('diary-transfer')));
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(notesText(tester), contains('What is done?'));
    // Group tags are top-level lines; the sentences sit in nested items.
    for (final tag in ['[KBT:CS-1]', '[KBT:CS-2]', '[KBT]']) {
      expect(notesText(tester), contains(tag));
    }
    expect(find.textContaining('from '), findsOneWidget); // the toast's window
    final deps = (await tester.runAsync(
      () => (db.select(
        db.actionDependenciesTable,
      )..where((t) => t.successorId.equals(mondayId))).get(),
    ))!;
    expect({for (final d in deps) d.predecessorId}, expected.toSet());
    await teardown(tester);
  });

  testWidgets('the expand toggle sits right of the What-is-done icon', (
    tester,
  ) async {
    setup(tester);
    final row = await seed(tester);
    await open(tester, existing: row);
    await expandNotes(tester);
    final toggle = find.byKey(const ValueKey('notes-expand-toggle'));
    final icon = find.byKey(const ValueKey('diary-transfer'));
    expect(toggle, findsOneWidget);
    expect(icon, findsOneWidget);
    final t = tester.getCenter(toggle);
    final i = tester.getCenter(icon);
    expect(t.dx, greaterThan(i.dx));
    expect((t.dy - i.dy).abs(), lessThan(8));
    await teardown(tester);
  });

  testWidgets('a new action keeps the expand toggle in the toolbar', (
    tester,
  ) async {
    setup(tester);
    await open(tester);
    await expandNotes(tester);
    expect(
      find.byKey(const ValueKey('notes-expand-toggle')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('diary-transfer')), findsNothing);
    await teardown(tester);
  });

  testWidgets('saving untouched keeps notes, even when only name changes', (
    tester,
  ) async {
    setup(tester);
    final row = await seed(tester, notes: _json1);
    await open(tester, existing: row);
    await tester.enterText(find.byType(TextFormField).first, 'Renamed');
    await save(tester);
    final after = await reload(tester);
    expect(after.name, 'Renamed');
    expect(after.notes, _json1);
    await teardown(tester);
  });

  testWidgets('onChanged then Save persists the JSON', (tester) async {
    setup(tester);
    final row = await seed(tester, notes: _json1);
    await open(tester, existing: row);
    editor(tester).onChanged(_json2);
    await save(tester);
    expect((await reload(tester)).notes, _json2);
    await teardown(tester);
  });

  testWidgets('onChanged(null) then Save clears the notes', (tester) async {
    setup(tester);
    final row = await seed(tester, notes: _json1);
    await open(tester, existing: row);
    editor(tester).onChanged(null);
    await save(tester);
    expect((await reload(tester)).notes, isNull);
    await teardown(tester);
  });

  testWidgets('a new action is created with the notes', (tester) async {
    setup(tester);
    await open(tester);
    await expandNotes(tester);
    expect(editor(tester).initialJson, isNull);
    await tester.enterText(find.byType(TextFormField).first, 'Fresh');
    editor(tester).onChanged(_json1);
    await save(tester);
    final row = await reload(tester);
    expect(row.name, 'Fresh');
    expect(row.notes, _json1);
    await teardown(tester);
  });

  testWidgets('expand toggle hides other sections and keeps editor state', (
    tester,
  ) async {
    setup(tester);
    final row = await seed(tester, notes: _json1);
    await open(tester, existing: row);
    expect(find.text('Connected actions'), findsOneWidget);
    final stateBefore = tester.state(find.byType(NotesEditor));

    editor(tester).onToggleExpand!();
    await tester.pump(const Duration(milliseconds: 400));
    expect(editor(tester).expanded, isTrue);
    // Really full screen: the Name field, the other sections, the title and
    // Cancel / Save are hidden; Save moves into the notes toolbar; the dialog
    // has no insets and no rounding.
    expect(find.widgetWithText(TextFormField, 'Task'), findsNothing);
    expect(find.text('Connected actions'), findsNothing);
    expect(find.text('Connected actions'), findsNothing);
    expect(find.text('Edit action'), findsNothing);
    expect(find.text('Cancel'), findsNothing);
    expect(find.byKey(const ValueKey('notes-save')), findsOneWidget);
    final dialog = tester.widget<AlertDialog>(
      find.byKey(const ValueKey('action-editor-dialog')),
    );
    expect(dialog.insetPadding, EdgeInsets.zero);
    expect(dialog.shape, isA<RoundedRectangleBorder>());
    // The editor box fills the screen height (less the chrome).
    final box = tester.getSize(find.byType(NotesEditor));
    expect(box.height, greaterThan(tester.view.physicalSize.height * 0.6));
    expect(tester.state(find.byType(NotesEditor)), same(stateBefore));

    editor(tester).onToggleExpand!();
    await tester.pump(const Duration(milliseconds: 400));
    expect(editor(tester).expanded, isFalse);
    expect(find.text('Connected actions'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'Task'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    expect(tester.state(find.byType(NotesEditor)), same(stateBefore));
    await teardown(tester);
  });

  testWidgets('Enter in Name saves the action together with notes', (
    tester,
  ) async {
    setup(tester);
    final row = await seed(tester, notes: _json1);
    await open(tester, existing: row);
    editor(tester).onChanged(_json2);
    await tester.enterText(find.byType(TextFormField).first, 'Entered');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await waitForWrite(tester);
    final after = await reload(tester);
    expect(after.name, 'Entered');
    expect(after.notes, _json2);
    expect(find.byType(AlertDialog), findsNothing);
    await teardown(tester);
  });

  testWidgets('calendar-drag path still shows the Notes section', (
    tester,
  ) async {
    setup(tester);
    final start = DateTime.utc(2026, 1, 5, 9);
    await open(tester, start: start, end: start.add(const Duration(hours: 1)));
    expect(find.byType(NotesEditor), findsNothing);
    expect(find.text('Notes'), findsOneWidget);
    await expandNotes(tester);
    expect(find.byType(NotesEditor), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('new action: Notes collapsed and no editor built', (
    tester,
  ) async {
    setup(tester);
    final before = NotesEditorState.createdCount;
    await open(tester);
    expect(notesTile(tester).initiallyExpanded, isFalse);
    expect(find.byType(NotesEditor), findsNothing);
    expect(NotesEditorState.createdCount, before);
    await teardown(tester);
  });

  testWidgets('existing action with notes opens expanded with the content', (
    tester,
  ) async {
    setup(tester);
    final row = await seed(tester, notes: _json1);
    await open(tester, existing: row);
    expect(notesTile(tester).initiallyExpanded, isTrue);
    expect(find.byType(NotesEditor), findsOneWidget);
    expect(
      tester
          .state<NotesEditorState>(find.byType(NotesEditor))
          .editorState
          .document
          .root
          .children
          .first
          .delta
          ?.toPlainText(),
      'Hi',
    );
    await teardown(tester);
  });

  testWidgets('existing action with null or empty notes opens collapsed', (
    tester,
  ) async {
    setup(tester);
    const emptyDoc =
        '{"document":{"type":"page","children":[{"type":"paragraph","data":{"delta":[]}}]}}';
    final row = await seed(tester, notes: emptyDoc);
    await open(tester, existing: row);
    expect(notesTile(tester).initiallyExpanded, isFalse);
    expect(find.byType(NotesEditor), findsNothing);
    await teardown(tester);
  });

  testWidgets(
    'expand, type, collapse, expand again keeps text; Save stores it',
    (tester) async {
      setup(tester);
      await open(tester);
      await tester.enterText(find.byType(TextFormField).first, 'Typed');
      await expandNotes(tester);
      await typeIntoNotes(tester, 'hello');
      await tester.tap(find.text('Notes'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(NotesEditor), findsNothing);
      await tester.tap(find.text('Notes'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(NotesEditor), findsOneWidget);
      expect(notesText(tester), 'hello');
      await save(tester);
      final row = await reload(tester);
      expect(row.notes, isNotNull);
      expect(row.notes, contains('hello'));
      await teardown(tester);
    },
  );

  testWidgets('clearing all text then Save stores null', (tester) async {
    setup(tester);
    final row = await seed(tester, notes: _json1);
    await open(tester, existing: row);
    final state = tester.state<NotesEditorState>(find.byType(NotesEditor));
    final node = state.editorState.document.root.children.first;
    await state.editorState.apply(
      state.editorState.transaction..deleteText(node, 0, 2),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await save(tester);
    expect((await reload(tester)).notes, isNull);
    await teardown(tester);
  });

  testWidgets(
    'never opening Notes leaves them null; opened notes survive Save',
    (tester) async {
      setup(tester);
      await open(tester);
      await tester.enterText(find.byType(TextFormField).first, 'Plain');
      await save(tester);
      expect((await reload(tester)).notes, isNull);
      await teardown(tester);

      final row = await tester.runAsync(
        () => db.select(db.actionsTable).getSingle(),
      );
      await tester.runAsync(
        () =>
            (db.update(db.actionsTable))
                .write(ActionsTableCompanion(notes: Value(_json1))),
      );
      final withNotes = await reload(tester);
      expect(withNotes.id, row!.id);
      await open(tester, existing: withNotes);
      await tester.enterText(find.byType(TextFormField).first, 'Renamed');
      await save(tester);
      expect((await reload(tester)).notes, _json1);
      await teardown(tester);
    },
  );

  testWidgets('Expand mode needs the section open and survives collapse', (
    tester,
  ) async {
    setup(tester);
    final row = await seed(tester, notes: _json1);
    await open(tester, existing: row);
    editor(tester).onToggleExpand!();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Connected actions'), findsNothing);
    await tester.tap(find.text('Notes'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(NotesEditor), findsNothing);
    expect(find.text('Connected actions'), findsOneWidget);
    await teardown(tester);
  });

  testWidgets('on a phone a long note does not trap the finger: the page scrolls', (
    tester,
  ) async {
    setup(tester);
    tester.view.physicalSize = const Size(375, 812);
    final paragraphs = [
      for (var i = 0; i < 60; i++)
        '{"type":"paragraph","data":{"delta":[{"insert":"line $i"}]}}',
    ].join(',');
    final longNotes =
        '{"document":{"type":"page","children":[$paragraphs]}}';
    final row = await seed(tester, notes: longNotes);
    await open(tester, existing: row);
    expect(find.byType(NotesEditor), findsOneWidget);
    ScrollableState pageScroll() => tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(const ValueKey('action-editor-dialog')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(find.byType(AppFlowyEditor));
    await tester.pump();
    final before = pageScroll().position.pixels;
    // The page can still move further down.
    final room = pageScroll().position.maxScrollExtent - before;
    expect(room, greaterThan(10));
    // Drag up INSIDE the notes box, far more than the note can scroll: the
    // editor reaches its end and hands the rest to the page.
    for (var i = 0; i < 24; i++) {
      await tester.drag(find.byType(AppFlowyEditor), const Offset(0, -150));
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(pageScroll().position.pixels, greaterThan(before + 10));
    await teardown(tester);
  });
}
