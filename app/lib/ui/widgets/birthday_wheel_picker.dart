import 'package:flutter/cupertino.dart' show CupertinoPicker;
import 'package:flutter/material.dart';

import '../dialog_stack.dart';

/// A picked birthday: [year] null = no year.
typedef BirthdayValue = ({int day, int month, int? year});

const List<String> kMonthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// Day / Month / Year wheels (phone). The Year wheel starts with "—" (no year);
/// the Day wheel follows the month's length (29 Feb is allowed without a
/// year). Pops a [BirthdayValue], or null on Cancel.
class BirthdayWheelPicker extends StatefulWidget {
  const BirthdayWheelPicker({super.key, this.day, this.month, this.year});

  final int? day;
  final int? month;
  final int? year;

  static const firstYear = 1900;

  static Future<BirthdayValue?> show(
    BuildContext context, {
    int? day,
    int? month,
    int? year,
  }) => showStackedDialog<BirthdayValue>(
    context: context,
    builder: (_) => BirthdayWheelPicker(day: day, month: month, year: year),
  );

  @override
  State<BirthdayWheelPicker> createState() => _BirthdayWheelPickerState();
}

class _BirthdayWheelPickerState extends State<BirthdayWheelPicker> {
  static const double _extent = 36;

  late int _day = widget.day ?? 1;
  late int _month = widget.month ?? 1;

  /// 0 = "—", else the year.
  late int _year = widget.year ?? 0;
  late final FixedExtentScrollController _dayCtl;
  late final FixedExtentScrollController _monthCtl;
  late final FixedExtentScrollController _yearCtl;
  final _thisYear = DateTime.now().year;

  int get _yearCount => _thisYear - BirthdayWheelPicker.firstYear + 2;

  int _yearIndex(int year) {
    if (year == 0) return 0;
    final i = year - BirthdayWheelPicker.firstYear + 1;
    return i.clamp(0, _yearCount - 1);
  }

  /// Length of the chosen month (leap year when there is no year).
  int get _maxDay => DateTime.utc(_year == 0 ? 2000 : _year, _month + 1, 0).day;

  @override
  void initState() {
    super.initState();
    _day = _day.clamp(1, _maxDay);
    _dayCtl = FixedExtentScrollController(initialItem: _day - 1);
    _monthCtl = FixedExtentScrollController(initialItem: _month - 1);
    _yearCtl = FixedExtentScrollController(initialItem: _yearIndex(_year));
  }

  @override
  void dispose() {
    _dayCtl.dispose();
    _monthCtl.dispose();
    _yearCtl.dispose();
    super.dispose();
  }

  /// After the month or year changed: pull the day back into the month.
  void _clampDay() {
    final max = _maxDay;
    if (_day > max) {
      _day = max;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_dayCtl.hasClients) _dayCtl.jumpToItem(_day - 1);
      });
    }
  }

  Widget _wheel({
    required Key key,
    required FixedExtentScrollController controller,
    required int count,
    required String Function(int) label,
    required ValueChanged<int> onChanged,
    required double width,
  }) {
    final style = Theme.of(context).textTheme.titleMedium;
    return SizedBox(
      width: width,
      height: 160,
      child: CupertinoPicker(
        key: key,
        scrollController: controller,
        itemExtent: _extent,
        onSelectedItemChanged: onChanged,
        children: [
          for (var i = 0; i < count; i++)
            Center(
              child: Text(label(i), style: style, maxLines: 1),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('birthday-wheel-dialog'),
      title: const Text('Birthday'),
      content: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _wheel(
            key: const ValueKey('birthday-wheel-day'),
            controller: _dayCtl,
            count: _maxDay,
            label: (i) => '${i + 1}',
            onChanged: (i) => _day = i + 1,
            width: 60,
          ),
          _wheel(
            key: const ValueKey('birthday-wheel-month'),
            controller: _monthCtl,
            count: 12,
            label: (i) => kMonthNames[i],
            onChanged: (i) => setState(() {
              _month = i + 1;
              _clampDay();
            }),
            width: 120,
          ),
          _wheel(
            key: const ValueKey('birthday-wheel-year'),
            controller: _yearCtl,
            count: _yearCount,
            label: (i) =>
                i == 0 ? '—' : '${BirthdayWheelPicker.firstYear + i - 1}',
            onChanged: (i) => setState(() {
              _year = i == 0 ? 0 : BirthdayWheelPicker.firstYear + i - 1;
              _clampDay();
            }),
            width: 80,
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('birthday-wheel-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('birthday-wheel-ok'),
          onPressed: () => Navigator.of(context).pop<BirthdayValue>((
            day: _day.clamp(1, _maxDay),
            month: _month,
            year: _year == 0 ? null : _year,
          )),
          child: const Text('OK'),
        ),
      ],
    );
  }
}
