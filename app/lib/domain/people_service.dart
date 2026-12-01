import 'package:drift/drift.dart';

import '../core/ids.dart';
import '../core/local_time.dart';
import '../core/number_rules.dart';
import '../core/text_rules.dart';
import '../core/time_codec.dart';
import '../data/database.dart';
import 'action_service.dart';
import 'app_settings_service.dart';
import 'dependency_service.dart';
import 'name_sort.dart';
import 'people_rules.dart';
import 'person_mentions.dart';

/// Another person already has this name (compared ignoring case).
class PersonNameTakenException implements Exception {
  const PersonNameTakenException(this.name);

  final String name;

  @override
  String toString() => 'There is already a person named "$name".';
}

/// "Schedule birthday" on a person without a birthday.
class PersonBirthdayMissingException implements Exception {
  const PersonBirthdayMissingException();

  @override
  String toString() => 'This person has no birthday set.';
}

/// Everything needed to bring a deleted person back.
class PersonDeleteUndo {
  const PersonDeleteUndo(this.row);

  final Person row;
}

/// A rename of a person and of every `+Old` in action names.
class PersonRenameUndo {
  const PersonRenameUndo(this.personId, this.oldName, this.actionNames);

  final String personId;
  final String oldName;

  /// action id -> its name before the rename.
  final Map<String, String> actionNames;
}

/// A deleted closeness level and the people that had it.
class ClosenessDeleteUndo {
  const ClosenessDeleteUndo(this.row, this.personIds);

  final PersonCloseness row;
  final List<String> personIds;
}

/// A deleted "Contact every" choice and the people that had it.
class FrequencyDeleteUndo {
  const FrequencyDeleteUndo(this.row, this.personIds);

  final PersonFrequency row;
  final List<String> personIds;
}

/// What "Schedule birthday" created ([giftId] null = the gift day was past).
class BirthdayScheduleResult {
  const BirthdayScheduleResult(this.birthdayId, this.giftId);

  final String birthdayId;
  final String? giftId;
}

const List<String> kFrequencyUnits = ['days', 'weeks', 'months', 'years'];

/// People, their closeness / "Contact every" lists, and the actions the People
/// section creates. Interactions are derived from action names (`+Name`).
class PeopleService {
  PeopleService(this.db, this.actions) : settings = AppSettingsService(db);

  final AppDatabase db;
  final ActionService actions;
  final AppSettingsService settings;

  /// Ids of the actions "Schedule birthday" makes for one birthday year.
  static String birthdayActionId(String personId, int year) =>
      deriveId(personId, 'birthday', year);
  static String giftActionId(String personId, int year) =>
      deriveId(personId, 'gift', year);

  // ---- watching ----------------------------------------------------------

  /// People sorted by name (emoji ignored).
  Stream<List<Person>> watchPeople() => db
      .select(db.peopleTable)
      .watch()
      .map((rows) => [...rows]..sort((a, b) => compareIgnoringEmoji(a.name, b.name)));

  Stream<List<PersonCloseness>> watchCloseness() =>
      (db.select(db.peopleClosenessTable)..orderBy([
            (t) => OrderingTerm.asc(t.position),
            (t) => OrderingTerm.asc(t.createdAt),
          ]))
          .watch();

  Stream<List<PersonFrequency>> watchFrequencies() =>
      (db.select(db.peopleFrequenciesTable)..orderBy([
            (t) => OrderingTerm.asc(t.position),
            (t) => OrderingTerm.asc(t.createdAt),
          ]))
          .watch();

  Future<Person?> person(String id) => (db.select(
    db.peopleTable,
  )..where((t) => t.id.equals(id))).getSingleOrNull();

  Future<List<Person>> people() => db.select(db.peopleTable).get();

  /// person id -> the actions that mention them (future ones included).
  Stream<Map<String, List<Interaction>>> watchInteractions() => db
      .customSelect(
        'SELECT 1',
        readsFrom: {db.actionsTable, db.peopleTable},
      )
      .watch()
      .asyncMap((_) => _interactionsByPerson());

  /// The interactions of one person.
  Future<List<Interaction>> interactionsOf(String personId) async =>
      (await _interactionsByPerson())[personId] ?? const [];

  /// The computed rows of the People lists (recomputed on every change of
  /// actions / people / lists / settings). [now] is read per emission.
  Stream<List<PersonRow>> watchRows({DateTime Function()? now}) => db
      .customSelect(
        'SELECT 1',
        readsFrom: {
          db.actionsTable,
          db.peopleTable,
          db.peopleClosenessTable,
          db.peopleFrequenciesTable,
          db.appSettingsTable,
        },
      )
      .watch()
      .asyncMap((_) => rows((now ?? () => DateTime.now().toUtc())()));

  /// The computed rows as of [nowUtc].
  Future<List<PersonRow>> rows(DateTime nowUtc) async {
    final all = await people();
    final closeness = {
      for (final c in await db.select(db.peopleClosenessTable).get()) c.id: c,
    };
    final frequencies = {
      for (final f in await db.select(db.peopleFrequenciesTable).get()) f.id: f,
    };
    final byPerson = await _interactionsByPerson();
    final birthdayTemplate = await settings.get(AppSettingKeys.birthdayName);

    final today = localDayStart(nowUtc);
    final birthdays = <String, DateTime>{};
    final derived = <String, String>{};
    for (final p in all) {
      if (p.birthDay == null || p.birthMonth == null) continue;
      final b = nextBirthday(p.birthDay!, p.birthMonth!, today);
      birthdays[p.id] = b;
      derived[p.id] = birthdayActionId(p.id, localYear(b));
    }
    final window = await _birthdayActionRows(
      today,
      calendarAddDays(today, 365),
      derived.values,
    );

    final out = <PersonRow>[];
    for (final p in all) {
      final ints = byPerson[p.id] ?? const <Interaction>[];
      final f = p.frequencyId == null ? null : frequencies[p.frequencyId];
      final spec = f == null ? null : FrequencySpec(f.n, f.unit);
      final last = lastContact(ints, nowUtc);
      final next = nextContact(ints, nowUtc, spec);
      final b = birthdays[p.id];
      final planned = nextPlanned(ints, nowUtc);
      Interaction? newest;
      for (final i in ints) {
        final at = i.at;
        if (at == null) continue;
        if (newest == null || at.isAfter(newest.at!)) newest = i;
      }
      out.add(
        PersonRow(
          id: p.id,
          name: p.name,
          closenessId: p.closenessId,
          closenessPosition: closeness[p.closenessId]?.position,
          frequencyId: p.frequencyId,
          frequencyPosition: f?.position,
          lastContact: last,
          nextContact: next,
          daysSince: last == null ? null : daysSince(last, nowUtc),
          daysToNext: next == null ? null : daysToNext(next, nowUtc),
          daysToScheduled: planned == null ? null : daysToNext(planned, nowUtc),
          nextBirthday: b,
          daysToBirthday: b == null ? null : daysToNext(b, nowUtc),
          hasBirthday: b != null,
          birthdayScheduled:
              b != null &&
              birthdayScheduled(
                birthdayName: fillMentionTemplate(birthdayTemplate, p.name),
                alsoNames: [
                  fillLegacyTemplate(birthdayTemplate, p.name),
                  fillLegacyTemplate(
                    AppSettingKeys.defaults[AppSettingKeys.birthdayName]!,
                    p.name,
                  ),
                ],
                derivedIds: {derived[p.id]!},
                actions: window,
                nowUtc: nowUtc,
              ),
          interactionCount: ints.length,
          newestInteraction: newest?.name,
        ),
      );
    }
    return out;
  }

  Future<List<BirthdayAction>> _birthdayActionRows(
    DateTime from,
    DateTime to,
    Iterable<String> derivedIds,
  ) async {
    final ids = derivedIds.toList();
    final marks = List.filled(ids.length, '?').join(',');
    final rows = await db
        .customSelect(
          'SELECT id, name, start_at FROM actions '
          'WHERE (start_at >= ? AND start_at < ?)'
          '${ids.isEmpty ? '' : ' OR id IN ($marks)'}',
          variables: [
            Variable.withString(dateTimeToDb(from)!),
            Variable.withString(dateTimeToDb(to)!),
            for (final id in ids) Variable.withString(id),
          ],
          readsFrom: {db.actionsTable},
        )
        .get();
    return [
      for (final r in rows)
        BirthdayAction(
          r.read<String>('id'),
          r.read<String>('name'),
          dateTimeFromDb(r.readNullable<String>('start_at')),
        ),
    ];
  }

  Future<Map<String, List<Interaction>>> _interactionsByPerson() async {
    final all = await people();
    final refs = [for (final p in all) PersonRef(p.id, p.name)];
    final rows = await db
        .customSelect(
          'SELECT id, name, start_at, end_at, is_all_day, updated_at '
          "FROM actions WHERE name LIKE '%+%'",
          readsFrom: {db.actionsTable},
        )
        .get();
    final out = <String, List<Interaction>>{};
    for (final r in rows) {
      final name = r.read<String>('name');
      final hits = findMentions(name, refs).map((m) => m.personId).toSet();
      if (hits.isEmpty) continue;
      final i = Interaction(
        actionId: r.read<String>('id'),
        name: name,
        startAt: dateTimeFromDb(r.readNullable<String>('start_at')),
        endAt: dateTimeFromDb(r.readNullable<String>('end_at')),
        isAllDay: r.read<bool>('is_all_day'),
        updatedAt: dateTimeFromDb(r.readNullable<String>('updated_at')),
      );
      for (final id in hits) {
        (out[id] ??= []).add(i);
      }
    }
    return out;
  }

  // ---- people ------------------------------------------------------------

  Future<void> _checkNameFree(String name, {String? exceptId}) async {
    final lower = name.toLowerCase();
    for (final p in await people()) {
      if (p.id != exceptId && p.name.toLowerCase() == lower) {
        throw PersonNameTakenException(name);
      }
    }
  }

  void _checkBirthday(int? day, int? month, int? year) {
    if (day == null && month == null) {
      if (year != null) {
        throw InvalidNumberException('A birth year needs a day and a month.');
      }
      return;
    }
    if (day == null || month == null) {
      throw InvalidNumberException('Give both the day and the month.');
    }
    if (month < 1 || month > 12) {
      throw InvalidNumberException('The month must be between 1 and 12.');
    }
    final last = DateTime.utc(2000, month + 1, 0).day; // leap year: 29 Feb ok
    if (day < 1 || day > last) {
      throw InvalidNumberException('That day does not exist in that month.');
    }
    if (year != null && (year < 1 || year > 9999)) {
      throw InvalidNumberException('The birth year must be between 1 and 9999.');
    }
  }

  /// Creates a person; returns the id. Throws [PersonNameTakenException].
  Future<String> createPerson({
    required String name,
    String? icon,
    String? closenessId,
    String? frequencyId,
    int? birthDay,
    int? birthMonth,
    int? birthYear,
    String? note,
  }) {
    final clean = requireName(name, what: 'name');
    _checkBirthday(birthDay, birthMonth, birthYear);
    return db.transaction(() async {
      await _checkNameFree(clean);
      final id = newId();
      final now = dateTimeToDb(DateTime.now())!;
      await db
          .into(db.peopleTable)
          .insert(
            PeopleTableCompanion.insert(
              id: id,
              name: clean,
              icon: Value(icon),
              closenessId: Value(closenessId),
              frequencyId: Value(frequencyId),
              birthDay: Value(birthDay),
              birthMonth: Value(birthMonth),
              birthYear: Value(birthYear),
              note: Value(note),
              createdAt: now,
              updatedAt: now,
            ),
          );
      return id;
    });
  }

  /// Updates the fields given (a `Value` that is absent = unchanged). The NAME
  /// changes only through [renamePerson], so `+Name` mentions follow it.
  Future<void> updatePerson(
    String id, {
    Value<String?> icon = const Value.absent(),
    Value<String?> closenessId = const Value.absent(),
    Value<String?> frequencyId = const Value.absent(),
    Value<int?> birthDay = const Value.absent(),
    Value<int?> birthMonth = const Value.absent(),
    Value<int?> birthYear = const Value.absent(),
    Value<String?> note = const Value.absent(),
  }) async {
    final p = await person(id);
    if (p == null) return;
    _checkBirthday(
      birthDay.present ? birthDay.value : p.birthDay,
      birthMonth.present ? birthMonth.value : p.birthMonth,
      birthYear.present ? birthYear.value : p.birthYear,
    );
    await (db.update(db.peopleTable)..where((t) => t.id.equals(id))).write(
      PeopleTableCompanion(
        icon: icon,
        closenessId: closenessId,
        frequencyId: frequencyId,
        birthDay: birthDay,
        birthMonth: birthMonth,
        birthYear: birthYear,
        note: note,
        updatedAt: Value(dateTimeToDb(DateTime.now())!),
      ),
    );
  }

  /// Deletes the person (their actions stay; `+Name` just stops being a link).
  /// Null = already gone.
  Future<PersonDeleteUndo?> deletePerson(String id) async {
    final row = await person(id);
    if (row == null) return null;
    await (db.delete(db.peopleTable)..where((t) => t.id.equals(id))).go();
    return PersonDeleteUndo(row);
  }

  Future<void> undoDeletePerson(PersonDeleteUndo u) async {
    await _checkNameFree(u.row.name, exceptId: u.row.id);
    await db.into(db.peopleTable).insertOnConflictUpdate(u.row);
  }

  /// Renames the person and every `+Old` in action names, in one transaction.
  /// Returns what [undoRename] needs (null = no such person / same name).
  Future<PersonRenameUndo?> renamePerson(String id, String newName) {
    final clean = requireName(newName, what: 'name');
    return db.transaction(() async {
      final p = await person(id);
      if (p == null || p.name == clean) return null;
      await _checkNameFree(clean, exceptId: id);
      final others = [
        for (final o in await people())
          if (o.id != id) o.name,
      ];
      final changed = <String, String>{};
      final rows = await db
          .customSelect(
            "SELECT id, name FROM actions WHERE name LIKE '%+%'",
            readsFrom: {db.actionsTable},
          )
          .get();
      for (final r in rows) {
        final old = r.read<String>('name');
        final next = renameMentions(old, p.name, clean, otherNames: others);
        if (next == old || next.runes.length > kMaxNameLength) continue;
        final actionId = r.read<String>('id');
        changed[actionId] = old;
        await _setActionName(actionId, next);
      }
      await _setPersonName(id, clean);
      return PersonRenameUndo(id, p.name, changed);
    });
  }

  Future<void> undoRename(PersonRenameUndo u) => db.transaction(() async {
    await _setPersonName(u.personId, u.oldName);
    for (final e in u.actionNames.entries) {
      await _setActionName(e.key, e.value);
    }
  });

  Future<void> _setActionName(String id, String name) => db.customUpdate(
    'UPDATE actions SET name = ? WHERE id = ?',
    variables: [Variable.withString(name), Variable.withString(id)],
    updates: {db.actionsTable},
  );

  Future<void> _setPersonName(String id, String name) =>
      (db.update(db.peopleTable)..where((t) => t.id.equals(id))).write(
        PeopleTableCompanion(
          name: Value(name),
          updatedAt: Value(dateTimeToDb(DateTime.now())!),
        ),
      );

  // ---- closeness levels --------------------------------------------------

  Future<String> createCloseness(String name, {int colorIndex = 0}) async {
    final clean = requireName(name, what: 'name');
    final rows = await db.select(db.peopleClosenessTable).get();
    final id = newId();
    final now = dateTimeToDb(DateTime.now())!;
    await db
        .into(db.peopleClosenessTable)
        .insert(
          PeopleClosenessTableCompanion.insert(
            id: id,
            name: clean,
            colorIndex: Value(colorIndex.clamp(0, 6)),
            position: Value(_nextPosition(rows.map((r) => r.position))),
            createdAt: now,
            updatedAt: now,
          ),
        );
    return id;
  }

  Future<void> updateCloseness(String id, {String? name, int? colorIndex}) =>
      (db.update(db.peopleClosenessTable)..where((t) => t.id.equals(id))).write(
        PeopleClosenessTableCompanion(
          name: name == null
              ? const Value.absent()
              : Value(requireName(name, what: 'name')),
          colorIndex: colorIndex == null
              ? const Value.absent()
              : Value(colorIndex.clamp(0, 6)),
          updatedAt: Value(dateTimeToDb(DateTime.now())!),
        ),
      );

  /// Moves the level one place up or down (rewrites the positions).
  Future<void> moveCloseness(String id, {required bool up}) =>
      db.transaction(() async {
        final rows =
            await (db.select(db.peopleClosenessTable)..orderBy([
                  (t) => OrderingTerm.asc(t.position),
                  (t) => OrderingTerm.asc(t.createdAt),
                ]))
                .get();
        final order = _moved([for (final r in rows) r.id], id, up);
        if (order == null) return;
        final now = dateTimeToDb(DateTime.now())!;
        for (var i = 0; i < order.length; i++) {
          final cur = rows.firstWhere((r) => r.id == order[i]);
          if (cur.position == i) continue;
          await (db.update(db.peopleClosenessTable)
                ..where((t) => t.id.equals(order[i])))
              .write(
                PeopleClosenessTableCompanion(
                  position: Value(i),
                  updatedAt: Value(now),
                ),
              );
        }
      });

  /// Deletes the level; its people keep no closeness (FK set null). Null =
  /// already gone.
  Future<ClosenessDeleteUndo?> deleteCloseness(String id) =>
      db.transaction(() async {
        final row = await (db.select(
          db.peopleClosenessTable,
        )..where((t) => t.id.equals(id))).getSingleOrNull();
        if (row == null) return null;
        final ids = [
          for (final p in await people())
            if (p.closenessId == id) p.id,
        ];
        // Explicit, so the people streams notify and the change is stamped.
        await (db.update(db.peopleTable)..where((t) => t.closenessId.equals(id)))
            .write(const PeopleTableCompanion(closenessId: Value(null)));
        await (db.delete(
          db.peopleClosenessTable,
        )..where((t) => t.id.equals(id))).go();
        return ClosenessDeleteUndo(row, ids);
      });

  Future<void> undoDeleteCloseness(ClosenessDeleteUndo u) =>
      db.transaction(() async {
        await db.into(db.peopleClosenessTable).insertOnConflictUpdate(u.row);
        for (final pid in u.personIds) {
          await (db.update(db.peopleTable)..where((t) => t.id.equals(pid)))
              .write(PeopleTableCompanion(closenessId: Value(u.row.id)));
        }
      });

  // ---- "Contact every" choices -------------------------------------------

  Future<String> createFrequency(int n, String unit) async {
    final (cn, cu) = _checkFrequency(n, unit);
    final rows = await db.select(db.peopleFrequenciesTable).get();
    final id = newId();
    final now = dateTimeToDb(DateTime.now())!;
    await db
        .into(db.peopleFrequenciesTable)
        .insert(
          PeopleFrequenciesTableCompanion.insert(
            id: id,
            n: cn,
            unit: cu,
            position: Value(_nextPosition(rows.map((r) => r.position))),
            createdAt: now,
            updatedAt: now,
          ),
        );
    return id;
  }

  Future<void> updateFrequency(String id, {int? n, String? unit}) {
    final (cn, cu) = _checkFrequency(n ?? 1, unit ?? 'days');
    return (db.update(db.peopleFrequenciesTable)..where((t) => t.id.equals(id)))
        .write(
          PeopleFrequenciesTableCompanion(
            n: n == null ? const Value.absent() : Value(cn),
            unit: unit == null ? const Value.absent() : Value(cu),
            updatedAt: Value(dateTimeToDb(DateTime.now())!),
          ),
        );
  }

  (int, String) _checkFrequency(int n, String unit) {
    if (n < 1 || n > 1000) {
      throw InvalidNumberException('Contact every must be 1 to 1000.');
    }
    if (!kFrequencyUnits.contains(unit)) {
      throw InvalidNumberException('Unknown unit "$unit".');
    }
    return (n, unit);
  }

  Future<void> moveFrequency(String id, {required bool up}) =>
      db.transaction(() async {
        final rows =
            await (db.select(db.peopleFrequenciesTable)..orderBy([
                  (t) => OrderingTerm.asc(t.position),
                  (t) => OrderingTerm.asc(t.createdAt),
                ]))
                .get();
        final order = _moved([for (final r in rows) r.id], id, up);
        if (order == null) return;
        final now = dateTimeToDb(DateTime.now())!;
        for (var i = 0; i < order.length; i++) {
          final cur = rows.firstWhere((r) => r.id == order[i]);
          if (cur.position == i) continue;
          await (db.update(db.peopleFrequenciesTable)
                ..where((t) => t.id.equals(order[i])))
              .write(
                PeopleFrequenciesTableCompanion(
                  position: Value(i),
                  updatedAt: Value(now),
                ),
              );
        }
      });

  Future<FrequencyDeleteUndo?> deleteFrequency(String id) =>
      db.transaction(() async {
        final row = await (db.select(
          db.peopleFrequenciesTable,
        )..where((t) => t.id.equals(id))).getSingleOrNull();
        if (row == null) return null;
        final ids = [
          for (final p in await people())
            if (p.frequencyId == id) p.id,
        ];
        await (db.update(db.peopleTable)..where((t) => t.frequencyId.equals(id)))
            .write(const PeopleTableCompanion(frequencyId: Value(null)));
        await (db.delete(
          db.peopleFrequenciesTable,
        )..where((t) => t.id.equals(id))).go();
        return FrequencyDeleteUndo(row, ids);
      });

  Future<void> undoDeleteFrequency(FrequencyDeleteUndo u) =>
      db.transaction(() async {
        await db.into(db.peopleFrequenciesTable).insertOnConflictUpdate(u.row);
        for (final pid in u.personIds) {
          await (db.update(db.peopleTable)..where((t) => t.id.equals(pid)))
              .write(PeopleTableCompanion(frequencyId: Value(u.row.id)));
        }
      });

  static int _nextPosition(Iterable<int> positions) =>
      positions.isEmpty ? 0 : positions.reduce((a, b) => a > b ? a : b) + 1;

  /// [ids] with [id] moved one place; null when it cannot move.
  static List<String>? _moved(List<String> ids, String id, bool up) {
    final i = ids.indexOf(id);
    final j = up ? i - 1 : i + 1;
    if (i < 0 || j < 0 || j >= ids.length) return null;
    final out = [...ids];
    out[i] = ids[j];
    out[j] = ids[i];
    return out;
  }

  // ---- actions the section creates ----------------------------------------

  Future<String> _meetName(Person p) async =>
      '${await settings.get(AppSettingKeys.meetPrefix)}+${p.name}';

  Future<Person> _requirePerson(String id) async {
    final p = await person(id);
    if (p == null) throw StateError('No such person: $id');
    return p;
  }

  /// An all-day "Meet +Name" on last contact + Contact every (when that is not
  /// past), else on today + the overdue days. Returns the action id.
  Future<String> scheduleInteraction(String personId, DateTime nowUtc) async {
    final p = await _requirePerson(personId);
    final ints = await interactionsOf(personId);
    final f = p.frequencyId == null
        ? null
        : await (db.select(
            db.peopleFrequenciesTable,
          )..where((t) => t.id.equals(p.frequencyId!))).getSingleOrNull();
    final day = scheduleDay(
      lastContact(ints, nowUtc),
      f == null ? null : FrequencySpec(f.n, f.unit),
      nowUtc,
      await settings.getInt(AppSettingKeys.overdueDays),
    );
    return actions.createAction(
      name: await _meetName(p),
      startAt: day,
      isAllDay: true,
    );
  }

  /// Like a template's Start: a timed "Meet +Name" from [nowUtc] for the
  /// person's average meeting length, with an open occurrence.
  Future<String> startInteraction(String personId, DateTime nowUtc) =>
      _meetNow(personId, nowUtc, finished: false);

  /// Like a template's Finish: an already finished "Meet +Name" ending at
  /// [nowUtc] (done, closed occurrence).
  Future<String> endInteraction(String personId, DateTime nowUtc) =>
      _meetNow(personId, nowUtc, finished: true);

  Future<String> _meetNow(
    String personId,
    DateTime nowUtc, {
    required bool finished,
  }) async {
    final p = await _requirePerson(personId);
    final name = await _meetName(p);
    final duration = averageInteractionDuration(
      await interactionsOf(personId),
      nowUtc,
    );
    final nowText = dateTimeToDb(nowUtc)!;
    final start = finished ? nowUtc.subtract(duration) : nowUtc;
    final end = finished ? nowUtc : nowUtc.add(duration);
    return db.transaction(() async {
      final id = await actions.createAction(
        name: name,
        startAt: start,
        endAt: end,
      );
      if (finished) {
        await (db.update(db.actionsTable)..where((t) => t.id.equals(id))).write(
          ActionsTableCompanion(
            done: const Value(true),
            completedAt: Value(nowText),
          ),
        );
      }
      await db
          .into(db.actionOccurrencesTable)
          .insert(
            ActionOccurrencesTableCompanion.insert(
              id: newId(),
              actionId: id,
              startedAt: Value(dateTimeToDb(start)),
              finishedAt: finished ? Value(nowText) : const Value.absent(),
              outcome: finished ? const Value('done') : const Value.absent(),
            ),
          );
      return id;
    });
  }

  /// Creates the NEXT birthday as an all-day action and, [gift days] before it,
  /// the gift action (skipped when that day is already past). Ids are derived
  /// from person + year, so doing it twice never duplicates.
  Future<BirthdayScheduleResult> scheduleBirthday(
    String personId,
    DateTime nowUtc,
  ) async {
    final p = await _requirePerson(personId);
    if (p.birthDay == null || p.birthMonth == null) {
      throw const PersonBirthdayMissingException();
    }
    final today = localDayStart(nowUtc);
    final day = nextBirthday(p.birthDay!, p.birthMonth!, today);
    final year = localYear(day);
    final giftDays = await settings.getInt(AppSettingKeys.giftDays);
    final birthdayName = await settings.fill(AppSettingKeys.birthdayName, p.name);
    final giftName = await settings.fill(AppSettingKeys.giftName, p.name);
    return db.transaction(() async {
      final birthdayId = await actions.createAction(
        id: birthdayActionId(p.id, year),
        name: birthdayName,
        startAt: day,
        isAllDay: true,
      );
      final giftDay = calendarAddDays(day, -giftDays);
      String? giftId;
      if (!giftDay.isBefore(today)) {
        giftId = await actions.createAction(
          id: giftActionId(p.id, year),
          name: giftName,
          startAt: giftDay,
          isAllDay: true,
        );
      }
      if (giftId != null) {
        await _linkGiftToBirthday(giftId, birthdayId);
      }
      return BirthdayScheduleResult(birthdayId, giftId);
    });
  }

  /// gift -> birthday (the gift is the birthday's previous action); skipped
  /// when the edge exists, a cycle is ignored.
  Future<void> _linkGiftToBirthday(String giftId, String birthdayId) async {
    final existing = await db
        .customSelect(
          'SELECT 1 FROM action_dependencies '
          'WHERE predecessor_id = ? AND successor_id = ?',
          variables: [
            Variable.withString(giftId),
            Variable.withString(birthdayId),
          ],
          readsFrom: {db.actionDependenciesTable},
        )
        .get();
    if (existing.isNotEmpty) return;
    try {
      await DependencyService(
        db,
      ).addDependency(predecessorId: giftId, successorId: birthdayId);
    } on DependencyCycleException {
      // Keep the two actions without the link.
    }
  }

  /// Makes the action [actionId] an interaction of [personId] by appending
  /// " +Name" to its name (unless it already mentions the person). Returns an
  /// undo that restores the old name, or null when nothing changed.
  Future<Future<void> Function()?> linkAction(
    String actionId,
    String personId,
  ) async {
    final p = await _requirePerson(personId);
    final row = await db
        .customSelect(
          'SELECT name FROM actions WHERE id = ?',
          variables: [Variable.withString(actionId)],
          readsFrom: {db.actionsTable},
        )
        .getSingleOrNull();
    if (row == null) return null;
    final old = row.read<String>('name');
    if (findMentions(old, [PersonRef(p.id, p.name)]).isNotEmpty) return null;
    final next = '$old +${p.name}';
    if (next.runes.length > kMaxNameLength) {
      throw InvalidNameException('The name would be too long.');
    }
    await _setActionName(actionId, next);
    return () => _setActionName(actionId, old);
  }
}
