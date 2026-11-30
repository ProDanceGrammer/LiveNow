/// Sort key for a name that may contain emoji / decoration: emoji anywhere
/// (pictographs, ZWJ U+200D, VS16 U+FE0F, skin tones U+1F3FB-1F3FF, flags,
/// keycap U+20E3) are removed, then the LEADING run of runes that are neither
/// a letter nor a digit (quotes, spaces, punctuation) is dropped and the rest
/// lower-cased. Ties are broken by the caller on the full name.
///
/// Limit: Dart compares strings by UTF-16 code unit, so Ukrainian letters that
/// sit outside the main Cyrillic run (і U+0456, ї U+0457, є U+0454, ґ U+0491)
/// sort after 'я', not in dictionary order.
String sortKeyIgnoringEmoji(String name) {
  // Emoji are dropped ANYWHERE (not only in front), so "Walk 🙂 home" sorts
  // like "Walk home"; the gap they leave is collapsed.
  final cleaned = name
      .replaceAll(_emoji, '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final runes = cleaned.runes.toList();
  var i = 0;
  while (i < runes.length && !_isLetterOrDigit(runes[i])) {
    i++;
  }
  return String.fromCharCodes(runes.sublist(i)).toLowerCase();
}

/// Compares two names by [sortKeyIgnoringEmoji], then by the full name.
int compareIgnoringEmoji(String a, String b) {
  final c = sortKeyIgnoringEmoji(a).compareTo(sortKeyIgnoringEmoji(b));
  return c != 0 ? c : a.compareTo(b);
}

/// Pictographs, ZWJ, VS16, skin tones, regional indicators (flags), keycap.
final _emoji = RegExp(
  // ignore: valid_regexps
  r'[\p{Extended_Pictographic}\u{200D}\u{FE0F}\u{1F3FB}-\u{1F3FF}'
  r'\u{1F1E6}-\u{1F1FF}\u{20E3}]',
  unicode: true,
);

final _letterOrDigit = RegExp(r'[\p{L}\p{N}]', unicode: true);

bool _isLetterOrDigit(int rune) {
  return _letterOrDigit.hasMatch(String.fromCharCode(rune));
}
