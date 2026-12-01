import 'dart:io' show Platform;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/number_rules.dart';
import '../../core/text_rules.dart';
import '../../data/database.dart';
import '../../domain/people_rules.dart';
import '../../domain/people_service.dart';
import '../account_icon_codec.dart';
import '../dialog_stack.dart';
import '../open_entity.dart';
import '../people_providers.dart';
import '../time_format.dart' show formatDate, wallFromUtc;
import '../undo.dart' show offerUndo, undoHistoryProvider;
import 'app_toast.dart';
import 'emoji_picker_button.dart';
import 'people_lists_dialogs.dart';
import 'person_icon.dart';

/// The edit menu of a person (People section): name, emoji or picture,
/// Closeness, Contact every, birthday, note and the interactions (actions with
/// `+Name`).
class PersonDialog extends ConsumerStatefulWidget {
  const PersonDialog({super.key, this.existing});

  final Person? existing;

  static Future<void> show(BuildContext context, {Person? existing}) =>
      showStackedDialog<void>(
        context: context,
        builder: (_) => PersonDialog(existing: existing),
      );

  @override
  ConsumerState<PersonDialog> createState() => _PersonDialogState();
}

class _PersonDialogState extends ConsumerState<PersonDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _emoji = TextEditingController();
  late final _day = TextEditingController(
    text: widget.existing?.birthDay?.toString() ?? '',
  );
  late final _month = TextEditingController(
    text: widget.existing?.birthMonth?.toString() ?? '',
  );
  late final _year = TextEditingController(
    text: widget.existing?.birthYear?.toString() ?? '',
  );
  late final _note = TextEditingController(text: widget.existing?.note ?? '');

  /// The stored picture (`png:<base64>`), or null.
  String? _picture;
  String? _closenessId;
  String? _frequencyId;
  String? _nameError;
  String? _birthdayError;
  String? _iconError;
  List<Interaction> _interactions = const [];

  @override
  void initState() {
    super.initState();
    final p = widget.existing;
    if (p != null) {
      final icon = p.icon;
      if (icon != null && icon.startsWith(kPersonPicturePrefix)) {
        _picture = icon;
      } else if (icon != null) {
        _emoji.text = icon;
      }
      _closenessId = p.closenessId;
      _frequencyId = p.frequencyId;
      _loadInteractions(p.id);
    }
  }

  Future<void> _loadInteractions(String id) async {
    final list = [...await ref.read(peopleServiceProvider).interactionsOf(id)];
    list.sort((a, b) {
      final x = a.at, y = b.at;
      if (x == null && y == null) return 0;
      if (x == null) return 1;
      if (y == null) return -1;
      return y.compareTo(x);
    });
    if (mounted) setState(() => _interactions = list);
  }

  @override
  void dispose() {
    for (final c in [_name, _emoji, _day, _month, _year, _note]) {
      c.dispose();
    }
    super.dispose();
  }

  String? get _effectiveIcon {
    if (_picture != null) return _picture;
    final e = _emoji.text.trim();
    return e.isEmpty ? null : e;
  }

  Future<void> _pickPicture() async {
    var pick = ref.read(accountIconPickerProvider);
    if (Platform.isIOS || Platform.isAndroid) {
      final photos = ref.read(accountIconPhotoPickerProvider);
      final fromPhotos = await showStackedDialog<bool>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('Picture'),
          children: [
            SimpleDialogOption(
              key: const ValueKey('icon-from-photos'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const ListTile(
                leading: Icon(Icons.photo_library_outlined),
                title: Text('Photo library'),
              ),
            ),
            SimpleDialogOption(
              key: const ValueKey('icon-from-files'),
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const ListTile(
                leading: Icon(Icons.folder_outlined),
                title: Text('Files'),
              ),
            ),
          ],
        ),
      );
      if (fromPhotos == null || !mounted) return;
      if (fromPhotos) pick = photos;
    }
    final bytes = await pick();
    if (bytes == null || !mounted) return;
    try {
      final encoded = await encodeAccountIcon(bytes);
      if (!mounted) return;
      setState(() {
        _picture = personPictureIcon(encoded);
        _emoji.clear();
        _iconError = null;
      });
    } on AccountIconException catch (e) {
      if (mounted) setState(() => _iconError = e.message);
    }
  }

  /// Day / month / year as ints (null = empty); sets [_birthdayError].
  ({int? day, int? month, int? year})? _readBirthday() {
    int? parse(TextEditingController c) {
      final t = c.text.trim();
      return t.isEmpty ? null : int.tryParse(t);
    }

    final empty = [_day, _month, _year].map((c) => c.text.trim().isEmpty);
    final bad = [_day, _month, _year].any(
      (c) => c.text.trim().isNotEmpty && int.tryParse(c.text.trim()) == null,
    );
    if (bad) {
      _birthdayError = 'Use whole numbers';
      return null;
    }
    if (empty.every((e) => e)) {
      _birthdayError = null;
      return (day: null, month: null, year: null);
    }
    final day = parse(_day), month = parse(_month), year = parse(_year);
    if (day == null || month == null) {
      _birthdayError = year != null && day == null && month == null
          ? 'A birth year needs a day and a month'
          : 'Give both the day and the month';
      return null;
    }
    if (month < 1 || month > 12) {
      _birthdayError = 'The month must be between 1 and 12';
      return null;
    }
    final last = DateTime.utc(2000, month + 1, 0).day;
    if (day < 1 || day > last) {
      _birthdayError = 'That day does not exist in that month';
      return null;
    }
    if (year != null && (year < 1 || year > 9999)) {
      _birthdayError = 'The year must be between 1 and 9999';
      return null;
    }
    _birthdayError = null;
    return (day: day, month: month, year: year);
  }

  Future<void> _save() async {
    setState(() => _nameError = null);
    final valid = _form.currentState!.validate();
    final birthday = _readBirthday();
    setState(() {});
    if (!valid || birthday == null) return;
    final navigator = Navigator.of(context);
    final overlay = rootOverlayOf(context);
    final history = ref.read(undoHistoryProvider.notifier);
    final service = ref.read(peopleServiceProvider);
    final existing = widget.existing;
    try {
      if (existing == null) {
        await service.createPerson(
          name: _name.text,
          icon: _effectiveIcon,
          closenessId: _closenessId,
          frequencyId: _frequencyId,
          birthDay: birthday.day,
          birthMonth: birthday.month,
          birthYear: birthday.year,
          note: _note.text.trim().isEmpty ? null : _note.text,
        );
      } else {
        // Rename first: it also renames `+Old` in action names (one Undo).
        final undo = await service.renamePerson(existing.id, _name.text);
        await service.updatePerson(
          existing.id,
          icon: Value(_effectiveIcon),
          closenessId: Value(_closenessId),
          frequencyId: Value(_frequencyId),
          birthDay: Value(birthday.day),
          birthMonth: Value(birthday.month),
          birthYear: Value(birthday.year),
          note: Value(_note.text.trim().isEmpty ? null : _note.text),
        );
        if (undo != null) {
          final n = undo.actionNames.length;
          offerUndo(
            overlay,
            history,
            'Renamed "${undo.oldName}" to "${_name.text.trim()}"'
            '${n == 0 ? '' : ' in $n action${n == 1 ? '' : 's'}'}',
            () => service.undoRename(undo),
          );
        }
      }
    } on PersonNameTakenException catch (e) {
      if (mounted) setState(() => _nameError = e.toString());
      return;
    } on InvalidNumberException catch (e) {
      if (mounted) setState(() => _birthdayError = e.text);
      return;
    } on InvalidNameException catch (e) {
      if (mounted) setState(() => _nameError = e.message);
      return;
    }
    if (navigator.mounted) navigator.pop();
  }

  Future<void> _delete() async {
    final p = widget.existing!;
    final ok = await showStackedDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete person?'),
        content: Text(
          '"${p.name}" will be deleted. Their actions stay, and "+${p.name}" '
          'stops being a link.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('person-delete-confirm'),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final navigator = Navigator.of(context);
    final overlay = rootOverlayOf(context);
    final history = ref.read(undoHistoryProvider.notifier);
    final service = ref.read(peopleServiceProvider);
    final undo = await service.deletePerson(p.id);
    if (undo == null) return;
    if (navigator.mounted) navigator.pop();
    offerUndo(
      overlay,
      history,
      'Deleted "${p.name}"',
      () => service.undoDeletePerson(undo),
    );
  }

  Widget _closenessChips() {
    final levels = ref.watch(peopleClosenessProvider).value ?? const [];
    return Wrap(
      spacing: 6,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('Closeness', style: Theme.of(context).textTheme.titleSmall),
        for (final c in levels)
          ChoiceChip(
            key: ValueKey('person-closeness-${c.id}'),
            avatar: ClosenessDot(index: c.colorIndex, size: 14),
            label: Text(c.name),
            visualDensity: VisualDensity.compact,
            selected: _closenessId == c.id,
            onSelected: (on) => setState(() => _closenessId = on ? c.id : null),
          ),
        ActionChip(
          key: const ValueKey('person-closeness-new'),
          avatar: const Icon(Icons.add, size: 16),
          label: const Text('New…'),
          visualDensity: VisualDensity.compact,
          onPressed: () async {
            final id = await showNewClosenessDialog(context, ref);
            if (id != null && mounted) setState(() => _closenessId = id);
          },
        ),
      ],
    );
  }

  Widget _frequencyChips() {
    final rows = ref.watch(peopleFrequenciesProvider).value ?? const [];
    return Wrap(
      spacing: 6,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('Contact every', style: Theme.of(context).textTheme.titleSmall),
        for (final f in rows)
          ChoiceChip(
            key: ValueKey('person-frequency-${f.id}'),
            label: Text(frequencyLabel(f.n, f.unit)),
            visualDensity: VisualDensity.compact,
            selected: _frequencyId == f.id,
            onSelected: (on) => setState(() => _frequencyId = on ? f.id : null),
          ),
        ActionChip(
          key: const ValueKey('person-frequency-new'),
          avatar: const Icon(Icons.add, size: 16),
          label: const Text('New…'),
          visualDensity: VisualDensity.compact,
          onPressed: () async {
            final id = await showNewFrequencyDialog(context, ref);
            if (id != null && mounted) setState(() => _frequencyId = id);
          },
        ),
      ],
    );
  }

  Widget _numField(
    Key key,
    TextEditingController c,
    String label,
    double width,
  ) => SizedBox(
    width: width,
    child: TextField(
      key: key,
      controller: c,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: InputDecoration(labelText: label, isDense: true),
    ),
  );

  Widget _interactionList() {
    final theme = Theme.of(context);
    if (_interactions.isEmpty) {
      return Text(
        'No actions with +${_name.text.trim().isEmpty ? 'Name' : _name.text.trim()} yet.',
        key: const ValueKey('person-interactions-empty'),
        style: theme.textTheme.bodySmall,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final i in _interactions)
          ListTile(
            key: ValueKey('person-interaction-${i.actionId}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(i.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: i.at == null
                ? null
                : Text(formatDate(wallFromUtc(i.at!))),
            onTap: () => openActionById(context, ref, i.actionId),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final existing = widget.existing;
    final year = int.tryParse(_year.text.trim());
    return AlertDialog(
      key: const ValueKey('person-dialog'),
      title: Row(
        children: [
          Expanded(child: Text(existing == null ? 'New person' : 'Edit person')),
          if (existing != null)
            IconButton(
              key: const ValueKey('person-delete'),
              tooltip: 'Delete',
              color: theme.colorScheme.error,
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: _delete,
            ),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    PersonIcon(
                      key: const ValueKey('person-icon-preview'),
                      name: _name.text,
                      icon: _effectiveIcon,
                      size: 56,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        key: const ValueKey('person-name'),
                        controller: _name,
                        autofocus: true,
                        decoration: InputDecoration(
                          labelText: 'Name',
                          errorText: _nameError,
                        ),
                        validator: (v) =>
                            nameFieldError(v, required: 'Name is required'),
                        onChanged: (_) => setState(() => _nameError = null),
                        onFieldSubmitted: (_) => _save(),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('person-emoji'),
                        controller: _emoji,
                        decoration: InputDecoration(
                          labelText: 'Emoji (optional)',
                          isDense: true,
                          suffixIcon: EmojiPickerButton(
                            controller: _emoji,
                            replace: true,
                            onChanged: () => setState(() => _picture = null),
                          ),
                        ),
                        onChanged: (_) => setState(() => _picture = null),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      key: const ValueKey('person-picture-pick'),
                      icon: const Icon(Icons.image_outlined),
                      label: Text(_picture == null ? 'Picture…' : 'Change'),
                      onPressed: _pickPicture,
                    ),
                    if (_picture != null)
                      IconButton(
                        key: const ValueKey('person-picture-remove'),
                        tooltip: 'Remove the picture',
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() => _picture = null),
                      ),
                  ],
                ),
                if (_iconError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      _iconError!,
                      key: const ValueKey('person-icon-error'),
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                const SizedBox(height: 12),
                _closenessChips(),
                const SizedBox(height: 8),
                _frequencyChips(),
                const SizedBox(height: 12),
                Text('Birthday', style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _numField(
                      const ValueKey('person-birth-day'),
                      _day,
                      'Day',
                      72,
                    ),
                    _numField(
                      const ValueKey('person-birth-month'),
                      _month,
                      'Month',
                      80,
                    ),
                    _numField(
                      const ValueKey('person-birth-year'),
                      _year,
                      'Year (optional)',
                      130,
                    ),
                    if (year != null)
                      Text(
                        'Born $year',
                        style: theme.textTheme.bodySmall,
                      ),
                  ],
                ),
                if (_birthdayError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      _birthdayError!,
                      key: const ValueKey('person-birthday-error'),
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('person-note'),
                  controller: _note,
                  minLines: 2,
                  maxLines: 5,
                  decoration: const InputDecoration(labelText: 'Note'),
                ),
                if (existing != null) ...[
                  const SizedBox(height: 16),
                  Text(
                    'Interactions (${_interactions.length})',
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  _interactionList(),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('person-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('person-save'),
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
