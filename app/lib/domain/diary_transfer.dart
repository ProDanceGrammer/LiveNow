import 'package:timezone/timezone.dart' as tz;

import 'duration_rules.dart';
import 'sequence_naming.dart';

/// "What is done?" - the pure rules behind the Notes button that turns the
/// finished work of the previous working day into a grouped checklist.

/// What the rules need to know about one action of that day.
class DiaryAction {
  const DiaryAction({
    required this.id,
    required this.name,
    required this.startAt,
  });

  final String id;
  final String name;
  final DateTime startAt;
}

/// One checklist line: the sub-tags of the name plus its sentence in the past.
class DiaryItem {
  const DiaryItem(this.text);

  /// e.g. `[JBT:DK-9358] Implemented feature.`
  final String text;
}

/// A top-level checklist line: the group tag, with its items below.
class DiaryGroup {
  const DiaryGroup(this.tag, this.items);

  /// e.g. `[Target:Jeremy]`
  final String tag;
  final List<DiaryItem> items;
}

class DiaryResult {
  const DiaryResult({required this.groups, required this.matchedIds});

  final List<DiaryGroup> groups;

  /// EVERY action that qualified (all `[#n]` variants, duplicates included):
  /// they all become Previous actions of the diary action.
  final List<String> matchedIds;

  bool get isEmpty => groups.isEmpty;
}

/// Block codes typed by the user (`KBT, Target:Jeremy`): split on commas and
/// whitespace, lower-cased; empty = no restriction.
List<String> parseBlockCodes(String? text) => [
  for (final c in (text ?? '').split(RegExp(r'[,;\s]+')))
    if (c.trim().isNotEmpty) c.trim().toLowerCase(),
];

final _tagRegex = RegExp(r'\[([^\[\]]+)\]');

/// Bracket tags at the start of [base] (after the optional `[#n]` prefix was
/// removed) and the rest of the name.
({List<String> tags, String rest}) splitTags(String base) {
  final tags = <String>[];
  var rest = base.trimLeft();
  while (true) {
    final m = _tagRegex.matchAsPrefix(rest);
    if (m == null) break;
    tags.add(m.group(1)!.trim());
    rest = rest.substring(m.end).trimLeft();
  }
  return (tags: tags, rest: rest.trim());
}

/// A tag matches a code when it is exactly that code (`KBT:CS-12`) or has
/// that key (`KBT`), ignoring case.
bool tagMatchesCode(String tag, String code) {
  final t = tag.toLowerCase();
  if (t == code) return true;
  final colon = t.indexOf(':');
  return colon > 0 && t.substring(0, colon).trim() == code;
}

/// A tag in its comparable form: lower-cased, inner whitespace collapsed and
/// spaces around ':' removed (`KBT : CS-12` == `kbt:cs-12`).
String normalizeTag(String tag) => tag
    .toLowerCase()
    .replaceAll(RegExp(r'\s+'), ' ')
    .replaceAll(RegExp(r'\s*:\s*'), ':')
    .trim();

typedef _Entry = ({
  String groupNorm,
  String groupTag,
  String key,
  DateTime at,
  String text,
});

class _Line {
  _Entry? entry;
  int lastSeq = 0;
  String lastRest = '';
}

/// Builds the checklist from the actions of the previous working day (already
/// restricted to finished, timed ones). An action is kept when it has at least
/// one tag and, if [codes] is not empty, one of its tags matches a code.
/// Runs of a chain (`[#1]`, `[#2]`...: `[#1]` starts a line, `[#n]` joins an
/// open chain with the same normalized tag list whose last run was `[#n-1]`,
/// preferring the same text) are one line, written from the NEWEST run's name; names without `[#n]` are
/// shown once per base name, at the earliest start. Groups are keyed by the
/// normalized first tag and shown in the newest spelling.
DiaryResult buildDiary(Iterable<DiaryAction> actions, List<String> codes) {
  final sorted = actions.toList()
    ..sort((a, b) => a.startAt.compareTo(b.startAt));
  final matched = <String>[];
  // Insertion order = first appearance; a chain run replaces its line's
  // content (newer name) but keeps the position.
  final lines = <_Line>[];
  final byName = <String>{};
  // Open chains per normalized tag list (see the doc above).
  final chains = <String, List<_Line>>{};
  for (final a in sorted) {
    final (seq, base) = parseSequencePrefix(a.name);
    final parts = splitTags(base);
    if (parts.tags.isEmpty) continue;
    if (codes.isNotEmpty &&
        !parts.tags.any((t) => codes.any((c) => tagMatchesCode(t, c)))) {
      continue;
    }
    matched.add(a.id);
    if (seq == null && !byName.add(base.trim().toLowerCase())) continue;

    final groupTag = '[${parts.tags.first}]';
    final subTags = [for (final t in parts.tags.skip(1)) '[$t]'];
    final sentence = parts.rest.isEmpty ? '' : _pastSentence(parts.rest);
    final text = [...subTags, if (sentence.isNotEmpty) sentence].join(' ');
    final entry = text.isEmpty
        ? null
        : (
            groupNorm: normalizeTag(parts.tags.first),
            groupTag: groupTag,
            key: subTags.join(' ').toLowerCase(),
            at: a.startAt,
            text: text,
          );

    if (seq == null) {
      lines.add(_Line()..entry = entry);
      continue;
    }
    final tagKey = parts.tags.map(normalizeTag).join('|');
    final restNorm = parts.rest.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final open = chains.putIfAbsent(tagKey, () => []);
    _Line? target;
    if (seq > 1) {
      // Prefer the same text; among equals the most recent open chain.
      final fitting = open.where((l) => l.lastSeq == seq - 1).toList();
      final same = fitting.where((l) => l.lastRest == restNorm);
      if (same.isNotEmpty) {
        target = same.last;
      } else if (fitting.isNotEmpty) {
        target = fitting.last;
      }
    }
    if (target == null) {
      target = _Line();
      lines.add(target);
      open.add(target);
    }
    target
      ..entry = entry
      ..lastSeq = seq
      ..lastRest = restNorm;
  }
  final groups = <String, List<_Entry>>{};
  final shownTag = <String, ({String tag, DateTime at})>{};
  for (final line in lines) {
    final e = line.entry;
    if (e == null) continue;
    groups.putIfAbsent(e.groupNorm, () => []).add(e);
    final cur = shownTag[e.groupNorm];
    if (cur == null || !e.at.isBefore(cur.at)) {
      shownTag[e.groupNorm] = (tag: e.groupTag, at: e.at);
    }
  }
  // Inside a group: by the tags after the group tag (name order, numbers
  // compared as numbers), then by the time of the action.
  int byTagThenTime(_Entry x, _Entry y) {
    final c = naturalCompare(x.key, y.key);
    return c != 0 ? c : x.at.compareTo(y.at);
  }

  return DiaryResult(
    groups: [
      for (final g in groups.keys)
        DiaryGroup(shownTag[g]!.tag, [
          for (final e in (groups[g]!..sort(byTagThenTime))) DiaryItem(e.text),
        ]),
    ],
    matchedIds: matched,
  );
}

/// Orders two strings like a person: runs of digits count as numbers
/// (`cs-999` < `cs-1000`), everything else compares by character.
int naturalCompare(String a, String b) {
  final re = RegExp(r'\d+|\D+');
  final pa = re.allMatches(a).map((m) => m.group(0)!).toList();
  final pb = re.allMatches(b).map((m) => m.group(0)!).toList();
  for (var i = 0; i < pa.length && i < pb.length; i++) {
    final x = pa[i], y = pb[i];
    final nx = int.tryParse(x), ny = int.tryParse(y);
    final c = (nx != null && ny != null) ? nx.compareTo(ny) : x.compareTo(y);
    if (c != 0) return c;
  }
  return pa.length.compareTo(pb.length);
}

/// Turns the first word of [rest] into the past tense and ends with a period.
String _pastSentence(String rest) {
  final trimmed = rest.replaceFirst(RegExp(r'[.\s]+$'), '');
  final m = RegExp(r'^(\S+)(.*)$', dotAll: true).firstMatch(trimmed);
  if (m == null) return '';
  return '${pastTense(m.group(1)!)}${m.group(2)}.';
}

const _irregular = {
  'make': 'made',
  'write': 'wrote',
  'run': 'ran',
  'do': 'did',
  'go': 'went',
  'build': 'built',
  'send': 'sent',
  'get': 'got',
  'give': 'gave',
  'take': 'took',
  'find': 'found',
  'read': 'read',
  'set': 'set',
  'put': 'put',
  'meet': 'met',
  'pay': 'paid',
  'buy': 'bought',
  'think': 'thought',
  'speak': 'spoke',
  'begin': 'began',
  'choose': 'chose',
  'hold': 'held',
  'keep': 'kept',
  'lead': 'led',
  'leave': 'left',
  'say': 'said',
  'see': 'saw',
  'sell': 'sold',
  'teach': 'taught',
  'tell': 'told',
  'bring': 'brought',
  'come': 'came',
  'draw': 'drew',
  'drive': 'drove',
  'eat': 'ate',
  'cut': 'cut',
  'learn': 'learned',
};

/// A small English past-tense algorithm (no dictionary of verbs): irregulars
/// from a short list, `-e` -> `-d`, consonant+`y` -> `-ied`, a doubled final
/// consonant for short consonant-vowel-consonant words (stop -> stopped),
/// otherwise `-ed`. Words that already end in `-ed`, acronyms and anything that
/// is not plain Latin letters stay as they are.
String pastTense(String word) {
  if (word.length < 2 || !RegExp(r'^[A-Za-z]+$').hasMatch(word)) return word;
  if (word == word.toUpperCase()) return word; // API, QA
  final lower = word.toLowerCase();
  String match(String past) => word[0] == word[0].toUpperCase()
      ? past[0].toUpperCase() + past.substring(1)
      : past;
  final irregular = _irregular[lower];
  if (irregular != null) return match(irregular);
  if (lower.endsWith('ed')) return word;
  if (lower.endsWith('e')) return '${word}d';
  if (RegExp(r'[^aeiou]y$').hasMatch(lower)) {
    return '${word.substring(0, word.length - 1)}ied';
  }
  if (lower.length <= 4 &&
      RegExp(r'^[^aeiou]{1,2}[aeiou][^aeiouwxy]$').hasMatch(lower)) {
    return '$word${word[word.length - 1]}ed';
  }
  return '${word}ed';
}

/// The Istanbul calendar day (as UTC instants, end exclusive) of the working
/// day before [reference]: the latest day in [workingWeekdays] (ISO 1-7)
/// strictly before the reference's own date. Null when no weekday is enabled.
({DateTime startUtc, DateTime endUtc})? previousWorkingDay(
  DateTime reference,
  Set<int> workingWeekdays,
  tz.Location location,
) {
  if (workingWeekdays.isEmpty) return null;
  final local = tz.TZDateTime.from(reference, location);
  var day = tz.TZDateTime(location, local.year, local.month, local.day);
  for (var i = 0; i < 7; i++) {
    day = tz.TZDateTime(location, day.year, day.month, day.day - 1);
    if (workingWeekdays.contains(day.weekday)) {
      final next = tz.TZDateTime(location, day.year, day.month, day.day + 1);
      return (startUtc: day.toUtc(), endUtc: next.toUtc());
    }
  }
  return null;
}

/// The key two actions share when they are "the same" diary action: the name
/// without the `[#n]` prefix (trimmed, lower-cased) plus the set of Blocks codes.
String sameDiaryKey(String name, String? blocks) {
  final (_, base) = parseSequencePrefix(name);
  final codes = parseBlockCodes(blocks).toSet().toList()..sort();
  return '${base.trim().toLowerCase()}|${codes.join(',')}';
}

/// The previous same action as far as the window needs it.
class DiaryPrevious {
  const DiaryPrevious({required this.startAt, this.endAt, this.legacyMinutes});

  final DateTime startAt;
  final DateTime? endAt;
  final int? legacyMinutes;

  DateTime get effectiveEnd =>
      endAt ??
      startAt.add(
        computeActionDuration(
          startAt: startAt,
          endAt: null,
          legacyEstimatedMinutes: legacyMinutes,
        ),
      );
}

/// How far back a window may reach.
const kDiaryMaxLookBack = Duration(days: 14);

/// The span the diary covers: from the end of the [previous] same action to the
/// start of this one ([selfStart], or [now] when unscheduled). No previous
/// action: the previous working day. Null when that day cannot be found.
({DateTime startUtc, DateTime endUtc, bool fromPrevious})? diaryWindow({
  required DateTime? selfStart,
  required DateTime now,
  required DiaryPrevious? previous,
  required Set<int> weekdays,
  required tz.Location location,
}) {
  final end = (selfStart ?? now).toUtc();
  if (previous == null) {
    final day = previousWorkingDay(end, weekdays, location);
    if (day == null) return null;
    return (startUtc: day.startUtc, endUtc: day.endUtc, fromPrevious: false);
  }
  var start = previous.effectiveEnd.toUtc();
  if (!start.isBefore(end)) start = previous.startAt.toUtc();
  final floor = end.subtract(kDiaryMaxLookBack);
  if (start.isBefore(floor)) start = floor;
  return (startUtc: start, endUtc: end, fromPrevious: true);
}

/// True when an action touches the window (strict overlap). A timed action
/// without an end lasts its default length; an all-day action covers its
/// app-zone day [day start, next day start).
bool touchesWindow({
  required DateTime? startAt,
  required DateTime? endAt,
  required bool isAllDay,
  int? legacyMinutes,
  required DateTime windowStart,
  required DateTime windowEnd,
  required tz.Location location,
}) {
  if (startAt == null) return false;
  DateTime from = startAt.toUtc();
  DateTime to;
  if (isAllDay) {
    final d = tz.TZDateTime.from(startAt, location);
    from = tz.TZDateTime(location, d.year, d.month, d.day).toUtc();
    to = tz.TZDateTime(location, d.year, d.month, d.day + 1).toUtc();
  } else {
    to =
        endAt?.toUtc() ??
        from.add(
          computeActionDuration(
            startAt: startAt,
            endAt: null,
            legacyEstimatedMinutes: legacyMinutes,
          ),
        );
  }
  return from.isBefore(windowEnd) && to.isAfter(windowStart);
}

/// "from Fri 21.11 11:00 to Mon 24.11 10:00" in the app zone.
String diaryWindowLabel(
  DateTime startUtc,
  DateTime endUtc,
  tz.Location location,
) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  String two(int n) => n.toString().padLeft(2, '0');
  String f(DateTime t) {
    final d = tz.TZDateTime.from(t, location);
    return '${days[d.weekday - 1]} ${two(d.day)}.${two(d.month)} '
        '${two(d.hour)}:${two(d.minute)}';
  }

  return 'from ${f(startUtc)} to ${f(endUtc)}';
}
