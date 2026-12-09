import 'package:flutter/material.dart';

import '../../domain/date_range_filter.dart';

/// The quick dates the action picker offers (a short list of [DatePreset]s).
const kPickerDatePresets = <DatePreset>[
  DatePreset.yesterday,
  DatePreset.today,
  DatePreset.thisWeek,
  DatePreset.lastWeek,
  DatePreset.thisMonth,
  DatePreset.lastMonth,
];

/// Short chip text of a range: 'Any date', 'Today', 'Yesterday', else 'd.m - d.m'.
String pickerDateLabel(DateRangeFilter range) {
  if (!range.active) return 'Any date';
  final p = range.preset;
  if (p == DatePreset.today || p == DatePreset.yesterday) return p!.label;
  final r = range.resolved();
  String day(DateTime? d) =>
      d == null ? '...' : '${DateRangeFilter.dayOf(d).day}.${DateRangeFilter.dayOf(d).month}';
  if (r.from != null && r.from == r.until) return day(r.from);
  return '${day(r.from)} – ${day(r.until)}';
}

/// A compact date-range button for the action picker: a chip that opens a short
/// menu of quick dates plus 'Custom...', and a small X while a range is set.
/// Keys: `pick-dates`, `pick-dates-<preset name>`, `pick-dates-custom`,
/// `pick-dates-clear`.
class ActionPickerDateChip extends StatelessWidget {
  const ActionPickerDateChip({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final DateRangeFilter value;
  final ValueChanged<DateRangeFilter> onChanged;

  Future<DateTime?> _pickDay(BuildContext context, DateTime? current) =>
      showDatePicker(
        context: context,
        initialDate: current == null
            ? DateTime.now()
            : DateRangeFilter.dayOf(current),
        firstDate: DateTime(2000),
        lastDate: DateTime(2100),
      );

  Future<void> _custom(BuildContext context) async {
    final shown = value.resolved();
    final from = await _pickDay(context, shown.from);
    if (from == null || !context.mounted) return;
    final until = await _pickDay(context, shown.until ?? DateTime(from.year, from.month, from.day));
    if (until == null) return;
    var a = DateRangeFilter.dayStart(from);
    var b = DateRangeFilter.dayStart(until);
    if (a.isAfter(b)) {
      final t = a;
      a = b;
      b = t;
    }
    onChanged(DateRangeFilter(from: a, until: b));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final active = value.active;
    final style = Theme.of(context).textTheme.bodySmall;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PopupMenuButton<String>(
          key: const ValueKey('pick-dates'),
          tooltip: 'Filter by date',
          padding: EdgeInsets.zero,
          onSelected: (v) {
            if (v == 'custom') {
              _custom(context);
            } else {
              onChanged(DateRangeFilter(preset: DatePreset.values.byName(v)));
            }
          },
          itemBuilder: (_) => [
            for (final p in kPickerDatePresets)
              PopupMenuItem<String>(
                key: ValueKey('pick-dates-${p.name}'),
                value: p.name,
                height: 36,
                child: Text(p.label),
              ),
            const PopupMenuDivider(),
            const PopupMenuItem<String>(
              key: ValueKey('pick-dates-custom'),
              value: 'custom',
              height: 36,
              child: Text('Custom…'),
            ),
          ],
          child: Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              border: Border.all(
                color: active ? scheme.primary : scheme.outline,
              ),
              borderRadius: BorderRadius.circular(15),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.event, size: 15, color: active ? scheme.primary : null),
                const SizedBox(width: 4),
                Text(pickerDateLabel(value), style: style),
              ],
            ),
          ),
        ),
        if (active)
          InkResponse(
            key: const ValueKey('pick-dates-clear'),
            radius: 14,
            onTap: () => onChanged(const DateRangeFilter()),
            child: const Padding(
              padding: EdgeInsets.all(4),
              child: Icon(Icons.close, size: 16),
            ),
          ),
      ],
    );
  }
}
