import 'package:flutter_test/flutter_test.dart';
import 'package:livenow/domain/person_mentions.dart';

void main() {
  const mom = PersonRef('mom', 'Mom');
  const aunt = PersonRef('aunt', 'Aunt');
  const olga = PersonRef('olga', 'Aunt Olga');
  const people = [mom, aunt, olga];

  test('finds a mention ignoring case, with the plus in the range', () {
    final m = findMentions('Call +mom today', people);
    expect(m, [const Mention('mom', 5, 9)]);
  });

  test('longest name wins at one position', () {
    expect(findMentions('Tea with +Aunt Olga', people).single.personId, 'olga');
    expect(findMentions('Tea with +Aunt.', people).single.personId, 'aunt');
  });

  test('word boundary after the name and a non-word char before the plus', () {
    expect(findMentions('+Momo', people), isEmpty);
    expect(findMentions('a+Mom', people), isEmpty);
    expect(findMentions('+Mom, +Mom', people), hasLength(2));
    expect(findMentions('(+Mom)', people).single.start, 1);
    expect(findMentions('+Mom', people).single.end, 4);
  });

  test('unicode names and case', () {
    const p = [PersonRef('o', 'Оля')];
    expect(
      findMentions('Зустріч +оЛЯ', p),
      hasLength(1),
    );
    expect(
      findMentions('Зустріч +Олясь', p),
      isEmpty,
    );
  });

  test('no people or no plus', () {
    expect(findMentions('Meet Mom', people), isEmpty);
    expect(findMentions('Meet +Mom', const []), isEmpty);
  });

  test('renameMentions replaces every mention only', () {
    expect(
      renameMentions('Meet +Mom and +mom, not Mom', 'Mom', 'Mum'),
      'Meet +Mum and +Mum, not Mom',
    );
    expect(renameMentions('Meet +Momo', 'Mom', 'Mum'), 'Meet +Momo');
  });

  test('renameMentions keeps a longer other name intact', () {
    expect(
      renameMentions(
        '+Aunt Olga and +Aunt',
        'Aunt',
        'Auntie',
        otherNames: ['Aunt Olga'],
      ),
      '+Aunt Olga and +Auntie',
    );
  });
}
