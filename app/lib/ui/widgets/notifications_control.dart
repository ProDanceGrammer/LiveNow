import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/notification_rules.dart';
import '../dialog_stack.dart';
import '../theme/glass_theme.dart';

/// The per-action notifications control (action editor and template editor): a
/// bell that mutes every notification of the action, and a "Notifications"
/// drop-down listing the "N before the start" entries with "+ Add…" on top.
/// Pure form state: the owner keeps the values and saves them with the action.
///
/// Keys: `notifications-bell`, `notifications-menu` (the drop-down button),
/// `notifications-add`, `notification-remove-<n><unit>`, and in the dialog
/// `notification-add-number`, `notification-add-unit`, `notification-add-ok`.
class NotificationsControl extends StatelessWidget {
  const NotificationsControl({
    super.key,
    required this.entries,
    required this.muted,
    required this.onEntriesChanged,
    required this.onMutedChanged,
  });

  final List<NotificationEntry> entries;
  final bool muted;
  final ValueChanged<List<NotificationEntry>> onEntriesChanged;
  final ValueChanged<bool> onMutedChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        IconButton(
          key: const ValueKey('notifications-bell'),
          tooltip: muted
              ? 'Notifications are off for this action (tap to turn on)'
              : 'Turn notifications off for this action',
          visualDensity: VisualDensity.compact,
          icon: Icon(
            muted
                ? Icons.notifications_off_outlined
                : Icons.notifications_none_rounded,
            size: 20,
          ),
          onPressed: () => onMutedChanged(!muted),
        ),
        MenuAnchor(
          menuChildren: [
            MenuItemButton(
              key: const ValueKey('notifications-add'),
              onPressed: () => _add(context),
              child: const Text('+ Add…'),
            ),
            for (final e in entries)
              MenuItemButton(
                key: ValueKey('notification-remove-${e.key}'),
                trailingIcon: const Icon(Icons.close, size: 16),
                onPressed: () => onEntriesChanged([
                  for (final o in entries)
                    if (o != e) o,
                ]),
                child: Text(e.label),
              ),
          ],
          builder: (context, controller, _) => TextButton.icon(
            key: const ValueKey('notifications-menu'),
            onPressed: () =>
                controller.isOpen ? controller.close() : controller.open(),
            icon: const Icon(Icons.arrow_drop_down, size: 20),
            iconAlignment: IconAlignment.end,
            label: Text(
              entries.isEmpty
                  ? 'Notifications'
                  : 'Notifications (${entries.length})',
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _add(BuildContext context) async {
    final entry = await showStackedDialog<NotificationEntry>(
      context: context,
      builder: (_) => const _AddNotificationDialog(),
    );
    if (entry == null) return;
    onEntriesChanged(normalizeNotifications([...entries, entry]));
  }
}

class _AddNotificationDialog extends StatefulWidget {
  const _AddNotificationDialog();

  @override
  State<_AddNotificationDialog> createState() => _AddNotificationDialogState();
}

class _AddNotificationDialogState extends State<_AddNotificationDialog> {
  final _number = TextEditingController();
  NotificationUnit _unit = NotificationUnit.minutes;
  String? _error;

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  void _ok() {
    final n = int.tryParse(_number.text.trim());
    if (n == null || n < 1 || n > kMaxNotificationCount) {
      setState(() => _error = 'Enter a whole number from 1 to 9999');
      return;
    }
    Navigator.of(context).pop(NotificationEntry(n, _unit));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add notification'),
      content: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 90,
            child: TextField(
              key: const ValueKey('notification-add-number'),
              controller: _number,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(errorText: _error, errorMaxLines: 3),
              onSubmitted: (_) => _ok(),
            ),
          ),
          const SizedBox(width: 12),
          DropdownButton<NotificationUnit>(
            key: const ValueKey('notification-add-unit'),
            value: _unit,
            dropdownColor: context.glass.fillDialog,
            items: [
              for (final u in NotificationUnit.values)
                DropdownMenuItem(value: u, child: Text(u.name)),
            ],
            onChanged: (u) => setState(() => _unit = u ?? _unit),
          ),
          const SizedBox(width: 8),
          const Padding(
            padding: EdgeInsets.only(top: 14),
            child: Text('before'),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('notification-add-ok'),
          onPressed: _ok,
          child: const Text('Add'),
        ),
      ],
    );
  }
}
