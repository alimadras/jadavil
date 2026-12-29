import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:jadavil/calendar/date_format.dart';
import 'package:jadavil/calendar/hijri.dart';
import 'package:jadavil/theme.dart';

/// Pick a Hijri day, month and year (tabular Misri calendar with the
/// reader's adjustment). Null when cancelled.
Future<HijriDate?> showHijriDatePicker(BuildContext context,
    {required HijriCalendar calendar, required HijriDate initial}) {
  return showDialog<HijriDate>(
    context: context,
    builder: (_) => _HijriPickerDialog(calendar: calendar, initial: initial),
  );
}

class _HijriPickerDialog extends StatefulWidget {
  const _HijriPickerDialog({required this.calendar, required this.initial});
  final HijriCalendar calendar;
  final HijriDate initial;

  @override
  State<_HijriPickerDialog> createState() => _HijriPickerDialogState();
}

class _HijriPickerDialogState extends State<_HijriPickerDialog> {
  late int _day = widget.initial.day;
  late int _month = widget.initial.month;
  late final _year = TextEditingController(text: '${widget.initial.year}');

  @override
  void dispose() {
    _year.dispose();
    super.dispose();
  }

  int? get _y {
    final y = int.tryParse(_year.text.trim());
    return y == null || y < 1 || y > 2000 ? null : y;
  }

  int get _days => widget.calendar.monthLength(_y ?? widget.initial.year, _month);

  @override
  Widget build(BuildContext context) {
    if (_day > _days) _day = _days;
    final y = _y;
    return AlertDialog(
      title: const Text('Go to a Hijri date'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            flex: 2,
            child: DropdownButtonFormField<int>(
              key: ValueKey('hijri_day_$_days'),
              initialValue: _day,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Day'),
              items: [for (var d = 1; d <= _days; d++) DropdownMenuItem(value: d, child: Text('$d'))],
              onChanged: (v) => setState(() => _day = v ?? _day),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 5,
            child: DropdownButtonFormField<int>(
              key: const ValueKey('hijri_month'),
              initialValue: _month,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Month'),
              items: [
                for (var m = 1; m <= 12; m++)
                  DropdownMenuItem(value: m, child: Text(kHijriMonths[m - 1], overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (v) => setState(() => _month = v ?? _month),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('hijri_year'),
          controller: _year,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)],
          decoration: InputDecoration(labelText: 'Year (AH)', errorText: y == null ? 'A year from 1 to 2000' : null),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        const Text('Shows the events of this day and month, in every year.',
            style: TextStyle(fontSize: 12, color: AppColors.onSurfaceMuted)),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('hijri_go'),
          onPressed: y == null ? null : () => Navigator.pop(context, widget.calendar.fromJdn(widget.calendar.toJdn(y, _month, _day))),
          child: const Text('Go'),
        ),
      ],
    );
  }
}
