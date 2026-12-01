import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/person_mentions.dart';
import '../open_entity.dart';
import '../people_providers.dart';

/// The spans of [name] with every `+Person` mention of [people] as an
/// underlined link (a [TapGestureRecognizer] calling [onTapPerson]); the text
/// itself is unchanged, so a measured layout stays identical. The caller owns
/// the recognizers (every `span.recognizer`) and must dispose them.
List<InlineSpan> actionNameSpans(
  String name,
  List<PersonRef> people, {
  TextStyle? base,
  required void Function(String personId) onTapPerson,
}) {
  final mentions = findMentions(name, people);
  if (mentions.isEmpty) return [TextSpan(text: name)];
  final decoration = TextDecoration.combine([
    TextDecoration.underline,
    ?base?.decoration,
  ]);
  final link = (base ?? const TextStyle()).copyWith(decoration: decoration);
  final out = <InlineSpan>[];
  var pos = 0;
  for (final m in mentions) {
    if (m.start > pos) out.add(TextSpan(text: name.substring(pos, m.start)));
    out.add(
      TextSpan(
        text: name.substring(m.start, m.end),
        style: link,
        mouseCursor: SystemMouseCursors.click,
        recognizer: TapGestureRecognizer()
          ..onTap = () => onTapPerson(m.personId),
      ),
    );
    pos = m.end;
  }
  if (pos < name.length) out.add(TextSpan(text: name.substring(pos)));
  return out;
}

/// An action's name where `+Person` mentions are links that open the person.
/// A name without `+` is a plain [Text] (no provider is watched).
/// [trailing] spans (e.g. a time line) follow the name in the same paragraph.
class ActionNameText extends StatelessWidget {
  const ActionNameText(
    this.name, {
    super.key,
    this.style,
    this.maxLines,
    this.overflow,
    this.trailing = const [],
  });

  final String name;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  final List<InlineSpan> trailing;

  @override
  Widget build(BuildContext context) {
    if (!name.contains('+')) {
      if (trailing.isEmpty) {
        return Text(name, style: style, maxLines: maxLines, overflow: overflow);
      }
      return Text.rich(
        TextSpan(style: style, children: [TextSpan(text: name), ...trailing]),
        maxLines: maxLines,
        overflow: overflow,
      );
    }
    return _LinkedName(
      name,
      style: style,
      maxLines: maxLines,
      overflow: overflow,
      trailing: trailing,
    );
  }
}

class _LinkedName extends ConsumerStatefulWidget {
  const _LinkedName(
    this.name, {
    required this.style,
    required this.maxLines,
    required this.overflow,
    required this.trailing,
  });

  final String name;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  final List<InlineSpan> trailing;

  @override
  ConsumerState<_LinkedName> createState() => _LinkedNameState();
}

class _LinkedNameState extends ConsumerState<_LinkedName> {
  List<InlineSpan> _spans = const [];
  List<PersonRef>? _people;
  String? _name;
  TextStyle? _style;

  void _disposeSpans() {
    for (final s in _spans) {
      if (s is TextSpan) (s.recognizer as TapGestureRecognizer?)?.dispose();
    }
    _spans = const [];
  }

  @override
  void dispose() {
    _disposeSpans();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final people = ref.watch(peopleRefsProvider);
    if (!identical(people, _people) ||
        widget.name != _name ||
        widget.style != _style) {
      _disposeSpans();
      _people = people;
      _name = widget.name;
      _style = widget.style;
      _spans = actionNameSpans(
        widget.name,
        people,
        base: widget.style,
        onTapPerson: (id) => openPersonById(context, ref, id),
      );
    }
    return Text.rich(
      TextSpan(style: widget.style, children: [..._spans, ...widget.trailing]),
      maxLines: widget.maxLines,
      overflow: widget.overflow,
    );
  }
}

/// Under the Name field of the action editor: "People: Mom, Aunt Olga" (each a
/// link), shown only while the typed name mentions someone.
class NameMentionsLine extends ConsumerWidget {
  const NameMentionsLine(this.controller, {super.key});

  final TextEditingController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        if (!value.text.contains('+')) return const SizedBox.shrink();
        final people = ref.watch(peopleRefsProvider);
        final ids = <String>{};
        final linked = <PersonRef>[
          for (final m in findMentions(value.text, people))
            if (ids.add(m.personId)) people.firstWhere((p) => p.id == m.personId),
        ];
        if (linked.isEmpty) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final small = theme.textTheme.bodySmall;
        return Padding(
          key: const ValueKey('name-mentions'),
          padding: const EdgeInsets.only(top: 4),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('People: ', style: small),
              for (var i = 0; i < linked.length; i++)
                InkWell(
                  key: ValueKey('name-mention-${linked[i].id}'),
                  onTap: () => openPersonById(context, ref, linked[i].id),
                  child: Text(
                    i < linked.length - 1
                        ? '${linked[i].name}, '
                        : linked[i].name,
                    style: small?.copyWith(
                      decoration: TextDecoration.underline,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
