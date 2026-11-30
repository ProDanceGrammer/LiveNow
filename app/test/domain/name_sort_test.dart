import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/domain/name_sort.dart';

void main() {
  test(
    'leading emoji, ZWJ sequences, skin tones, arrows and quotes are skipped',
    () {
      expect(
        sortKeyIgnoringEmoji('↗️ Занесення в Notion'),
        'занесення в notion',
      );
      expect(
        sortKeyIgnoringEmoji('👨🏻‍👩🏻‍👦🏻‍👦🏻 Поговорити з рідними 38'),
        'поговорити з рідними 38',
      );
      expect(
        sortKeyIgnoringEmoji('👐🏻 🫂 🫦Тактильність+Поцілунки+Обійми'),
        'тактильність+поцілунки+обійми',
      );
      expect(sortKeyIgnoringEmoji('✍🏻 Купити…'), 'купити…');
      expect(sortKeyIgnoringEmoji('"Quoted" word'), 'quoted" word');
      expect(sortKeyIgnoringEmoji('Plain'), 'plain');
      expect(sortKeyIgnoringEmoji(''), '');
      expect(sortKeyIgnoringEmoji('🙂🙂'), '');
    },
  );

  test('a leading digit is kept; emoji anywhere are removed', () {
    expect(sortKeyIgnoringEmoji('7 days 🙂'), '7 days');
  });

  test('emoji in the middle, flags, ZWJ and keycaps are ignored', () {
    expect(sortKeyIgnoringEmoji('Walk 🙂 home'), 'walk home');
    expect(sortKeyIgnoringEmoji('Trip 🇹🇷 plan'), 'trip plan');
    expect(sortKeyIgnoringEmoji('Family 👨‍👩‍👧 dinner'), 'family dinner');
    expect(sortKeyIgnoringEmoji('Wave 👋🏽 hi'), 'wave hi');
    expect(sortKeyIgnoringEmoji('1️⃣ first'), '1 first');
    // Equal keys fall back to the full name.
    expect(compareIgnoringEmoji('A 🙂 b', 'A b'), isNot(0));
    expect(compareIgnoringEmoji('A 🙂 c', 'Ab') < 0, isTrue);
  });

  test('sorts Latin and Cyrillic names by letters, ignoring emoji', () {
    final names = [
      '✍🏻 Купити…',
      'banana',
      '↗️ Занесення в Notion',
      '👨🏻‍👩🏻‍👦🏻‍👦🏻 Поговорити з рідними 38',
      'Apple',
      '👐🏻 🫂 🫦Тактильність+Поцілунки+Обійми',
      '🍎 apple',
    ]..sort(compareIgnoringEmoji);
    expect(names, [
      'Apple', // ties with '🍎 apple' on the key: full-name order ('A' < '🍎')
      '🍎 apple',
      'banana',
      '↗️ Занесення в Notion',
      '✍🏻 Купити…',
      '👨🏻‍👩🏻‍👦🏻‍👦🏻 Поговорити з рідними 38',
      '👐🏻 🫂 🫦Тактильність+Поцілунки+Обійми',
    ]);
  });

  test('Dart code-unit order: Ukrainian і sorts after я', () {
    expect(compareIgnoringEmoji('Іван', 'Яблуко') > 0, isTrue);
  });
}
