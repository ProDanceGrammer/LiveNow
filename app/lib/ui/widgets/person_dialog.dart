import 'dart:io' show Platform;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/number_rules.dart';
import '../../core/text_rules.dart';
import '../../data/database.dart';
import '../../domain/action_service.dart' show ActionDraft;
import '../../domain/app_settings_service.dart';
import '../../domain/people_rules.dart';
import '../../domain/people_service.dart';
import '../account_icon_codec.dart';
import '../dialog_stack.dart';
import '../layout.dart';
import '../open_entity.dart';
import '../people_providers.dart';
import '../time_format.dart' show formatDate, wallFromUtc;
import '../undo.dart' show offerUndo, undoHistoryProvider;
import 'action_editor.dart';
import 'action_picker_dialog.dart';
import 'app_toast.dart';
import 'birthday_wheel_picker.dart';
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
  late final _note = TextEditingController(text: widget.existing?.note ?? '');

  /// The stored picture (`png:<base64>`), or null.
  String? _picture;
  String? _closenessId;
  String? _frequencyId;
  int? _bDay;
  int? _bMonth;
  int? _bYear;

  /// Desktop: save the day and month only, whatever year was picked.
  bool _noYear = false;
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
      _bDay = p.birthDay;
      _bMonth = p.birthMonth;
      _bYear = p.birthYear;
      _noYear = p.birthDay != null && p.birthYear == null;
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
    for (final c in [_name, _emoji, _note]) {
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

  bool get _hasBirthday => _bDay != null && _bMonth != null;

  /// "12 March 1990", "12 March" or "Not set".
  String get _birthdayText {
    if (!_hasBirthday) return 'Not set';
    final y = _noYear || _bYear == null ? '' : ' $_bYear';
    return '$_bDay ${kMonthNames[_bMonth! - 1]}$y';
  }

  Future<void> _pickBirthday() async {
    if (usePhoneLayout(context)) {
      final v = await BirthdayWheelPicker.show(
        context,
        day: _bDay,
        month: _bMonth,
        year: _bYear,
      );
      if (v == null || !mounted) return;
      setState(() {
        _bDay = v.day;
        _bMonth = v.month;
        _bYear = v.year;
        _noYear = v.year == null;
        _birthdayError = null;
      });
      return;
    }
    final now = DateTime.now();
    final last = DateTime(now.year, 12, 31);
    var initial = _hasBirthday
        ? DateTime(_bYear ?? 2000, _bMonth!, _bDay!)
        : now;
    if (initial.isAfter(last)) initial = last;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1900),
      lastDate: last,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _bDay = picked.day;
      _bMonth = picked.month;
      _bYear = _noYear ? null : picked.year;
      _birthdayError = null;
    });
  }

  void _clearBirthday() => setState(() {
    _bDay = _bMonth = _bYear = null;
    _noYear = false;
    _birthdayError = null;
  });

  Future<void> _toggleNoYear(bool on) async {
    setState(() => _noYear = on);
    // Unticked with no year known: choose the year now.
    if (!on && _bYear == null) await _pickBirthday();
  }

  Widget _birthdayField() {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: InkWell(
            key: const ValueKey('person-birthday-field'),
            borderRadius: BorderRadius.circular(8),
            onTap: _pickBirthday,
            child: InputDecorator(
              decoration: const InputDecoration(
                isDense: true,
                suffixIcon: Icon(Icons.calendar_month_outlined, size: 20),
              ),
              child: Text(
                _birthdayText,
                key: const ValueKey('person-birthday-text'),
                style: _hasBirthday
                    ? theme.textTheme.bodyLarge
                    : theme.textTheme.bodyLarge?.copyWith(
                        color: theme.hintColor,
                      ),
              ),
            ),
          ),
        ),
        if (_hasBirthday)
          IconButton(
            key: const ValueKey('person-birthday-clear'),
            tooltip: 'Clear the birthday',
            icon: const Icon(Icons.close),
            onPressed: _clearBirthday,
          ),
      ],
    );
  }

  Future<void> _save() async {
    setState(() => _nameError = null);
    final valid = _form.currentState!.validate();
    final birthday = (
      day: _bDay,
      month: _bMonth,
      year: _noYear ? null : _bYear,
    );
    if (!valid) return;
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

  /// "New..." opens the action editor with "Meet +Name" typed in; "Link
  /// existing action..." appends " +Name" to a chosen action.
  Widget _interactionButtons() {
    final saved = widget.existing != null;
    Widget tip(Widget child) =>
        saved ? child : Tooltip(message: 'Save the person first', child: child);
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        tip(
          OutlinedButton.icon(
            key: const ValueKey('person-interaction-new'),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('New…'),
            onPressed: saved ? _newInteraction : null,
          ),
        ),
        tip(
          OutlinedButton.icon(
            key: const ValueKey('person-interaction-link'),
            icon: const Icon(Icons.link, size: 18),
            label: const Text('Link existing action…'),
            onPressed: saved ? _linkInteraction : null,
          ),
        ),
      ],
    );
  }

  Future<void> _newInteraction() async {
    final p = widget.existing!;
    final service = ref.read(peopleServiceProvider);
    final prefix = await service.settings.get(AppSettingKeys.meetPrefix);
    if (!mounted) return;
    await ActionEditorDialog.show(
      context,
      initialDraft: ActionDraft(name: '$prefix+${p.name}'),
    );
    if (mounted) await _loadInteractions(p.id);
  }

  Future<void> _linkInteraction() async {
    final p = widget.existing!;
    final overlay = rootOverlayOf(context);
    final history = ref.read(undoHistoryProvider.notifier);
    final service = ref.read(peopleServiceProvider);
    final picked = await ActionPickerDialog.show(
      context,
      excludeIds: {for (final i in _interactions) i.actionId},
    );
    if (picked == null) return;
    final undo = await service.linkAction(picked.id, p.id);
    if (undo == null) {
      showInfoToast(overlay, '"${picked.name}" already mentions +${p.name}.');
    } else {
      offerUndo(
        overlay,
        history,
        'Linked "${picked.name}" to +${p.name}',
        () async {
          await undo();
          if (mounted) await _loadInteractions(p.id);
        },
      );
    }
    if (mounted) await _loadInteractions(p.id);
  }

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
                _birthdayField(),
                if (_hasBirthday && !usePhoneLayout(context))
                  CheckboxListTile(
                    key: const ValueKey('person-birthday-no-year'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: const Text('No year'),
                    value: _noYear,
                    onChanged: (v) => _toggleNoYear(v ?? false),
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
                const SizedBox(height: 16),
                Text(
                  'Interactions (${_interactions.length})',
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 4),
                if (existing != null) _interactionList(),
                _interactionButtons(),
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
