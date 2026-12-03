import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/number_rules.dart';
import '../../core/text_rules.dart';
import '../../data/database.dart';
import '../../domain/app_settings_service.dart';
import '../../domain/people_service.dart';
import '../dialog_stack.dart';
import '../people_providers.dart';
import '../theme/glass_theme.dart';
import '../undo.dart' show offerUndo, undoHistoryProvider;
import '../urgency_colors.dart';
import 'app_toast.dart';

/// Shows [e] (a friendly message for the known exceptions) as a toast.
void _toastError(BuildContext context, Object e) {
  final text = switch (e) {
    InvalidNumberException() => e.text,
    InvalidNameException() => e.message,
    _ => '$e',
  };
  showInfoToast(rootOverlayOf(context), text);
}

/// A swatch of Closeness colour [index].
class ClosenessDot extends StatelessWidget {
  const ClosenessDot({super.key, required this.index, this.size = 18});

  final int index;
  final double size;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final c = closenessColors(index, dark: dark);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: c.bg,
        border: Border.all(color: urgencyOutline(c.bg, dark: dark)),
      ),
    );
  }
}

/// A text field that saves on submit and when it loses focus (not per key).
class _CommitField extends StatefulWidget {
  const _CommitField({
    super.key,
    required this.initial,
    required this.onCommit,
    this.decoration = const InputDecoration(isDense: true),
    this.keyboardType,
    this.formatters,
    this.validator,
  });

  final String initial;
  final ValueChanged<String> onCommit;
  final InputDecoration decoration;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? formatters;

  /// null = fine, else the message under the field (nothing is saved).
  final String? Function(String)? validator;

  @override
  State<_CommitField> createState() => _CommitFieldState();
}

class _CommitFieldState extends State<_CommitField> {
  late final _controller = TextEditingController(text: widget.initial);
  final _focus = FocusNode();
  String? _error;
  late String _saved = widget.initial;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _commit();
    });
  }

  @override
  void didUpdateWidget(_CommitField old) {
    super.didUpdateWidget(old);
    // Changed elsewhere (undo, another device): follow it unless being edited.
    if (widget.initial != old.initial &&
        widget.initial != _saved &&
        !_focus.hasFocus) {
      _controller.text = widget.initial;
      _saved = widget.initial;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _commit() {
    final text = _controller.text;
    final problem = widget.validator?.call(text);
    setState(() => _error = problem);
    if (problem != null || text == _saved) return;
    _saved = text;
    widget.onCommit(text);
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _controller,
    focusNode: _focus,
    keyboardType: widget.keyboardType,
    inputFormatters: widget.formatters,
    decoration: widget.decoration.copyWith(errorText: _error),
    onSubmitted: (_) => _commit(),
  );
}

// ---- "+ New..." prompts (also used by the person dialog) ----------------------

/// Asks for a Closeness name and creates the level; returns its id (null =
/// cancelled).
Future<String?> showNewClosenessDialog(BuildContext context, WidgetRef ref) async {
  final service = ref.read(peopleServiceProvider);
  final count = (ref.read(peopleClosenessProvider).value ?? const []).length;
  final name = await showStackedDialog<String>(
    context: context,
    builder: (_) => const _NamePrompt(title: 'New closeness level'),
  );
  if (name == null || name.trim().isEmpty) return null;
  try {
    return await service.createCloseness(
      name,
      colorIndex: count % kClosenessColorCount,
    );
  } catch (e) {
    if (context.mounted) _toastError(context, e);
    return null;
  }
}

class _NamePrompt extends StatefulWidget {
  const _NamePrompt({required this.title});

  final String title;

  @override
  State<_NamePrompt> createState() => _NamePromptState();
}

class _NamePromptState extends State<_NamePrompt> {
  final _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      key: const ValueKey('closeness-prompt-name'),
      controller: _name,
      autofocus: true,
      decoration: const InputDecoration(labelText: 'Name'),
      onSubmitted: (v) => Navigator.of(context).pop(v),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const ValueKey('closeness-prompt-ok'),
        onPressed: () => Navigator.of(context).pop(_name.text),
        child: const Text('Add'),
      ),
    ],
  );
}

/// Asks for "Contact every" (n + unit) and creates it; returns the id.
Future<String?> showNewFrequencyDialog(BuildContext context, WidgetRef ref) async {
  final service = ref.read(peopleServiceProvider);
  final picked = await showStackedDialog<(int, String)>(
    context: context,
    builder: (_) => const _FrequencyPrompt(),
  );
  if (picked == null) return null;
  try {
    return await service.createFrequency(picked.$1, picked.$2);
  } catch (e) {
    if (context.mounted) _toastError(context, e);
    return null;
  }
}

class _FrequencyPrompt extends StatefulWidget {
  const _FrequencyPrompt();

  @override
  State<_FrequencyPrompt> createState() => _FrequencyPromptState();
}

class _FrequencyPromptState extends State<_FrequencyPrompt> {
  final _n = TextEditingController(text: '1');
  String _unit = 'weeks';
  String? _error;

  @override
  void dispose() {
    _n.dispose();
    super.dispose();
  }

  void _ok() {
    final n = int.tryParse(_n.text.trim());
    if (n == null || n < 1 || n > 1000) {
      setState(() => _error = 'Enter a whole number from 1 to 1000');
      return;
    }
    Navigator.of(context).pop((n, _unit));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('New "Contact every"'),
    content: Row(
      children: [
        SizedBox(
          width: 80,
          child: TextField(
            key: const ValueKey('freq-prompt-n'),
            controller: _n,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(labelText: 'Every', errorText: _error),
            onSubmitted: (_) => _ok(),
          ),
        ),
        const SizedBox(width: 12),
        DropdownButton<String>(
          key: const ValueKey('freq-prompt-unit'),
          value: _unit,
          dropdownColor: context.glass.fillDialog,
          items: [
            for (final u in kFrequencyUnits)
              DropdownMenuItem(value: u, child: Text(u)),
          ],
          onChanged: (v) => setState(() => _unit = v ?? _unit),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const ValueKey('freq-prompt-ok'),
        onPressed: _ok,
        child: const Text('Add'),
      ),
    ],
  );
}

// ---- Closeness levels editor --------------------------------------------------

/// "Closeness levels": add, rename, colour, reorder and delete (with Undo).
class ClosenessLevelsDialog extends ConsumerStatefulWidget {
  const ClosenessLevelsDialog({super.key});

  static Future<void> show(BuildContext context) => showStackedDialog<void>(
    context: context,
    builder: (_) => const ClosenessLevelsDialog(),
  );

  @override
  ConsumerState<ClosenessLevelsDialog> createState() =>
      _ClosenessLevelsDialogState();
}

class _ClosenessLevelsDialogState extends ConsumerState<ClosenessLevelsDialog> {
  final _newName = TextEditingController();

  @override
  void dispose() {
    _newName.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final name = _newName.text;
    if (name.trim().isEmpty) return;
    final count = (ref.read(peopleClosenessProvider).value ?? const []).length;
    try {
      await ref
          .read(peopleServiceProvider)
          .createCloseness(name, colorIndex: count % kClosenessColorCount);
      _newName.clear();
    } catch (e) {
      if (mounted) _toastError(context, e);
    }
  }

  Future<void> _delete(PersonCloseness c) async {
    final overlay = rootOverlayOf(context);
    final history = ref.read(undoHistoryProvider.notifier);
    final service = ref.read(peopleServiceProvider);
    final undo = await service.deleteCloseness(c.id);
    if (undo == null) return;
    offerUndo(
      overlay,
      history,
      'Deleted "${c.name}"',
      () => service.undoDeleteCloseness(undo),
    );
  }

  @override
  Widget build(BuildContext context) {
    final levels = ref.watch(peopleClosenessProvider).value ?? const [];
    final service = ref.read(peopleServiceProvider);
    return AlertDialog(
      key: const ValueKey('closeness-dialog'),
      title: const Text('Closeness levels'),
      content: SizedBox(
        width: 460,
        height: 420,
        child: Column(
          children: [
            Expanded(
              child: levels.isEmpty
                  ? const Center(child: Text('No levels yet.'))
                  : ListView(
                      children: [
                        for (var i = 0; i < levels.length; i++)
                          _row(context, service, levels, i),
                      ],
                    ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('closeness-new-name'),
                    controller: _newName,
                    decoration: const InputDecoration(
                      labelText: 'New level',
                      isDense: true,
                    ),
                    onSubmitted: (_) => _add(),
                  ),
                ),
                IconButton(
                  key: const ValueKey('closeness-add'),
                  tooltip: 'Add',
                  icon: const Icon(Icons.add),
                  onPressed: _add,
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('closeness-close'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }

  Widget _row(
    BuildContext context,
    PeopleService service,
    List<PersonCloseness> levels,
    int i,
  ) {
    final c = levels[i];
    return Padding(
      key: ValueKey('closeness-row-${c.id}'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          PopupMenuButton<int>(
            key: ValueKey('closeness-color-${c.id}'),
            tooltip: 'Colour',
            onSelected: (v) =>
                service.updateCloseness(c.id, colorIndex: v),
            itemBuilder: (_) => [
              for (var k = 0; k < kClosenessColorCount; k++)
                PopupMenuItem(
                  key: ValueKey('closeness-color-${c.id}-$k'),
                  value: k,
                  child: Row(
                    children: [
                      ClosenessDot(index: k),
                      if (k == c.colorIndex) ...[
                        const SizedBox(width: 8),
                        const Icon(Icons.check, size: 16),
                      ],
                    ],
                  ),
                ),
            ],
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: ClosenessDot(index: c.colorIndex, size: 22),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _CommitField(
              key: ValueKey('closeness-name-${c.id}'),
              initial: c.name,
              validator: (v) => nameFieldError(v, required: 'Required'),
              onCommit: (v) async {
                try {
                  await service.updateCloseness(c.id, name: v);
                } catch (e) {
                  if (context.mounted) _toastError(context, e);
                }
              },
            ),
          ),
          IconButton(
            key: ValueKey('closeness-up-${c.id}'),
            tooltip: 'Move up',
            icon: const Icon(Icons.arrow_upward, size: 18),
            onPressed: i == 0
                ? null
                : () => service.moveCloseness(c.id, up: true),
          ),
          IconButton(
            key: ValueKey('closeness-down-${c.id}'),
            tooltip: 'Move down',
            icon: const Icon(Icons.arrow_downward, size: 18),
            onPressed: i == levels.length - 1
                ? null
                : () => service.moveCloseness(c.id, up: false),
          ),
          IconButton(
            key: ValueKey('closeness-delete-${c.id}'),
            tooltip: 'Delete',
            color: Theme.of(context).colorScheme.error,
            icon: const Icon(Icons.delete_outline_rounded, size: 20),
            onPressed: () => _delete(c),
          ),
        ],
      ),
    );
  }
}

// ---- "Contact every" editor ---------------------------------------------------

/// "Contact every": n + unit, reorder and delete (with Undo).
class FrequenciesDialog extends ConsumerStatefulWidget {
  const FrequenciesDialog({super.key});

  static Future<void> show(BuildContext context) => showStackedDialog<void>(
    context: context,
    builder: (_) => const FrequenciesDialog(),
  );

  @override
  ConsumerState<FrequenciesDialog> createState() => _FrequenciesDialogState();
}

class _FrequenciesDialogState extends ConsumerState<FrequenciesDialog> {
  final _newN = TextEditingController(text: '1');
  String _newUnit = 'weeks';

  @override
  void dispose() {
    _newN.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final n = int.tryParse(_newN.text.trim());
    if (n == null) {
      showInfoToast(rootOverlayOf(context), 'Enter a whole number.');
      return;
    }
    try {
      await ref.read(peopleServiceProvider).createFrequency(n, _newUnit);
    } catch (e) {
      if (mounted) _toastError(context, e);
    }
  }

  Future<void> _delete(PersonFrequency f) async {
    final overlay = rootOverlayOf(context);
    final history = ref.read(undoHistoryProvider.notifier);
    final service = ref.read(peopleServiceProvider);
    final undo = await service.deleteFrequency(f.id);
    if (undo == null) return;
    offerUndo(
      overlay,
      history,
      'Deleted "${frequencyLabel(f.n, f.unit)}"',
      () => service.undoDeleteFrequency(undo),
    );
  }

  Widget _unitDropdown(Key key, String value, ValueChanged<String> onChanged) =>
      DropdownButton<String>(
        key: key,
        value: value,
        dropdownColor: context.glass.fillDialog,
        items: [
          for (final u in kFrequencyUnits)
            DropdownMenuItem(value: u, child: Text(u)),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      );

  @override
  Widget build(BuildContext context) {
    final rows = ref.watch(peopleFrequenciesProvider).value ?? const [];
    final service = ref.read(peopleServiceProvider);
    return AlertDialog(
      key: const ValueKey('frequencies-dialog'),
      title: const Text('Contact every'),
      content: SizedBox(
        width: 460,
        height: 420,
        child: Column(
          children: [
            Expanded(
              child: rows.isEmpty
                  ? const Center(child: Text('No choices yet.'))
                  : ListView(
                      children: [
                        for (var i = 0; i < rows.length; i++)
                          Padding(
                            key: ValueKey('freq-row-${rows[i].id}'),
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 72,
                                  child: _CommitField(
                                    key: ValueKey('freq-n-${rows[i].id}'),
                                    initial: '${rows[i].n}',
                                    keyboardType: TextInputType.number,
                                    formatters: [
                                      FilteringTextInputFormatter.digitsOnly,
                                    ],
                                    validator: (v) {
                                      final n = int.tryParse(v.trim());
                                      return n == null || n < 1 || n > 1000
                                          ? '1 to 1000'
                                          : null;
                                    },
                                    onCommit: (v) async {
                                      try {
                                        await service.updateFrequency(
                                          rows[i].id,
                                          n: int.parse(v.trim()),
                                          unit: rows[i].unit,
                                        );
                                      } catch (e) {
                                        if (context.mounted) {
                                          _toastError(context, e);
                                        }
                                      }
                                    },
                                  ),
                                ),
                                const SizedBox(width: 12),
                                _unitDropdown(
                                  ValueKey('freq-unit-${rows[i].id}'),
                                  rows[i].unit,
                                  (u) => service.updateFrequency(
                                    rows[i].id,
                                    n: rows[i].n,
                                    unit: u,
                                  ),
                                ),
                                const Spacer(),
                                IconButton(
                                  key: ValueKey('freq-up-${rows[i].id}'),
                                  tooltip: 'Move up',
                                  icon: const Icon(
                                    Icons.arrow_upward,
                                    size: 18,
                                  ),
                                  onPressed: i == 0
                                      ? null
                                      : () => service.moveFrequency(
                                          rows[i].id,
                                          up: true,
                                        ),
                                ),
                                IconButton(
                                  key: ValueKey('freq-down-${rows[i].id}'),
                                  tooltip: 'Move down',
                                  icon: const Icon(
                                    Icons.arrow_downward,
                                    size: 18,
                                  ),
                                  onPressed: i == rows.length - 1
                                      ? null
                                      : () => service.moveFrequency(
                                          rows[i].id,
                                          up: false,
                                        ),
                                ),
                                IconButton(
                                  key: ValueKey('freq-delete-${rows[i].id}'),
                                  tooltip: 'Delete',
                                  color: Theme.of(context).colorScheme.error,
                                  icon: const Icon(
                                    Icons.delete_outline_rounded,
                                    size: 20,
                                  ),
                                  onPressed: () => _delete(rows[i]),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                SizedBox(
                  width: 72,
                  child: TextField(
                    key: const ValueKey('freq-new-n'),
                    controller: _newN,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(
                      labelText: 'Every',
                      isDense: true,
                    ),
                    onSubmitted: (_) => _add(),
                  ),
                ),
                const SizedBox(width: 12),
                _unitDropdown(
                  const ValueKey('freq-new-unit'),
                  _newUnit,
                  (u) => setState(() => _newUnit = u),
                ),
                const Spacer(),
                IconButton(
                  key: const ValueKey('freq-add'),
                  tooltip: 'Add',
                  icon: const Icon(Icons.add),
                  onPressed: _add,
                ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('frequencies-close'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

// ---- Settings: the "People" group ----------------------------------------------

/// The People block of the Settings page: the five synced names / numbers and
/// the two list editors.
class PeopleSettingsPanel extends ConsumerWidget {
  const PeopleSettingsPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final values =
        ref.watch(peopleSettingsProvider).value ?? AppSettingKeys.defaults;
    final settings = ref.read(peopleServiceProvider).settings;

    Future<void> save(String key, String value) async {
      try {
        await settings.set(key, value);
      } catch (e) {
        if (context.mounted) _toastError(context, e);
      }
    }

    Widget field(
      String keyName,
      String settingKey,
      String label, {
      String? helper,
      bool number = false,
      String? Function(String)? validator,
    }) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: _CommitField(
        key: ValueKey(keyName),
        initial: values[settingKey] ?? AppSettingKeys.defaults[settingKey]!,
        keyboardType: number ? TextInputType.number : null,
        formatters: number ? [FilteringTextInputFormatter.digitsOnly] : null,
        decoration: InputDecoration(
          labelText: label,
          helperText: helper,
          helperMaxLines: 2,
          isDense: true,
        ),
        validator: validator,
        onCommit: (v) => save(settingKey, v),
      ),
    );

    String? days(String v, int max) {
      final n = int.tryParse(v.trim());
      return n == null || n < 0 || n > max ? 'A whole number, 0 to $max' : null;
    }

    String? template(String v) => v.trim().isEmpty
        ? 'Required'
        : !v.contains('{Name}')
        ? 'Must contain {Name}'
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        field(
          'settings-people-meet-prefix',
          AppSettingKeys.meetPrefix,
          'Meet prefix',
          helper: 'A scheduled meeting is named "<prefix>+Name"',
          validator: (v) => v.trim().isEmpty ? 'Required' : null,
        ),
        field(
          'settings-people-overdue-days',
          AppSettingKeys.overdueDays,
          'Days after an overdue contact',
          helper:
              'Schedule interaction on an overdue person goes this many days '
              'from today',
          number: true,
          validator: (v) => days(v, 365),
        ),
        field(
          'settings-people-birthday-name',
          AppSettingKeys.birthdayName,
          'Birthday action name',
          helper: '{Name} is replaced by the person',
          validator: template,
        ),
        field(
          'settings-people-gift-name',
          AppSettingKeys.giftName,
          'Gift action name',
          helper:
              '{Name} is replaced by the person; the gift is not counted as an interaction',
          validator: template,
        ),
        field(
          'settings-people-gift-days',
          AppSettingKeys.giftDays,
          'Gift days before the birthday',
          number: true,
          validator: (v) => days(v, 365),
        ),
        ListTile(
          key: const ValueKey('settings-people-closeness'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          leading: const Icon(Icons.favorite_border),
          title: const Text('Closeness levels'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => ClosenessLevelsDialog.show(context),
        ),
        ListTile(
          key: const ValueKey('settings-people-frequencies'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          leading: const Icon(Icons.update),
          title: const Text('Contact every'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => FrequenciesDialog.show(context),
        ),
      ],
    );
  }
}
