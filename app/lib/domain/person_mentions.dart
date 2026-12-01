/// `+Name` mentions of people in an action name (pure).
///
/// A mention is `+` followed by a person's FULL name, ignoring case. The
/// character before `+` is the start of the text or anything that is not a
/// letter/digit; the character after the name is the end or not a
/// letter/digit. At one position the longest name wins ("+Aunt Olga" is
/// "Aunt Olga", not "Aunt").
library;

class PersonRef {
  const PersonRef(this.id, this.name);

  final String id;
  final String name;
}

class Mention {
  const Mention(this.personId, this.start, this.end);

  final String personId;

  /// Range in the action name, [start] at the `+`, [end] exclusive.
  final int start;
  final int end;

  @override
  bool operator ==(Object other) =>
      other is Mention &&
      other.personId == personId &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(personId, start, end);

  @override
  String toString() => 'Mention($personId, $start..$end)';
}

final _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);

bool _isWordChar(String s, int index) {
  if (index < 0 || index >= s.length) return false;
  final unit = s.codeUnitAt(index);
  // A low surrogate: look at the whole rune.
  if (unit >= 0xDC00 && unit <= 0xDFFF && index > 0) {
    return _letterOrDigit.hasMatch(s.substring(index - 1, index + 1));
  }
  if (unit >= 0xD800 && unit <= 0xDBFF && index + 1 < s.length) {
    return _letterOrDigit.hasMatch(s.substring(index, index + 2));
  }
  return _letterOrDigit.hasMatch(s[index]);
}

/// All mentions of [people] in [actionName], left to right, not overlapping.
List<Mention> findMentions(String actionName, List<PersonRef> people) {
  if (!actionName.contains('+') || people.isEmpty) return const [];
  final named = [
    for (final p in people)
      if (p.name.trim().isNotEmpty) (p.id, p.name.trim()),
  ]..sort((a, b) => b.$2.length.compareTo(a.$2.length));
  final out = <Mention>[];
  var i = 0;
  while (i < actionName.length) {
    if (actionName[i] != '+' || (i > 0 && _isWordChar(actionName, i - 1))) {
      i++;
      continue;
    }
    Mention? hit;
    for (final (id, name) in named) {
      final end = i + 1 + name.length;
      if (end > actionName.length) continue;
      if (actionName.substring(i + 1, end).toLowerCase() !=
          name.toLowerCase()) {
        continue;
      }
      if (_isWordChar(actionName, end)) continue;
      hit = Mention(id, i, end);
      break;
    }
    if (hit == null) {
      i++;
    } else {
      out.add(hit);
      i = hit.end;
    }
  }
  return out;
}

/// [actionName] with every `+oldName` replaced by `+newName`. [otherNames]
/// (the other people) keep a longer name that starts with [oldName] intact:
/// renaming "Aunt" leaves "+Aunt Olga" alone.
String renameMentions(
  String actionName,
  String oldName,
  String newName, {
  Iterable<String> otherNames = const [],
}) {
  const marker = '\u0001old';
  final hits = findMentions(actionName, [
    PersonRef(marker, oldName),
    for (final n in otherNames) PersonRef('other', n),
  ]).where((m) => m.personId == marker).toList();
  if (hits.isEmpty) return actionName;
  final b = StringBuffer();
  var pos = 0;
  for (final m in hits) {
    b.write(actionName.substring(pos, m.start));
    b.write('+$newName');
    pos = m.end;
  }
  b.write(actionName.substring(pos));
  return b.toString();
}
