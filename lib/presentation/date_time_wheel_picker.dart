import 'package:flutter/material.dart';

/// A dialog with three wheels for choosing a date and a time.
///
/// When [minimumDateTime] or [maximumDateTime] is set, out-of-range values are
/// never offered: the date wheel skips disallowed days, and the time wheels
/// only list times that are valid for the selected day.
class DateTimeWheelPicker extends StatefulWidget {
  const DateTimeWheelPicker({
    super.key,
    required this.initialDateTime,
    this.title = 'Choose date and time',
    this.minimumDateTime,
    this.maximumDateTime,
  });

  final DateTime initialDateTime;
  final String title;

  /// Earliest selectable date and time, inclusive.
  final DateTime? minimumDateTime;

  /// Latest selectable date and time, inclusive.
  final DateTime? maximumDateTime;

  @override
  State<DateTimeWheelPicker> createState() => _DateTimeWheelPickerState();
}

class _DateTimeWheelPickerState extends State<DateTimeWheelPicker> {
  late final DateTime _firstDate;
  late final DateTime _lastDate;
  late final int _dateCount;
  late DateTime _selectedDate;
  late int _selectedHour;
  late int _selectedMinute;

  bool get _hasTimeBounds =>
      widget.minimumDateTime != null || widget.maximumDateTime != null;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialDateTime;
    final min = widget.minimumDateTime;
    final max = widget.maximumDateTime;
    final currentYear = DateTime.now().year;
    _firstDate = min != null
        ? DateTime(min.year, min.month, min.day)
        : DateTime(
            (initial.year < currentYear ? initial.year : currentYear) - 100,
          );
    _lastDate = max != null
        ? DateTime(max.year, max.month, max.day)
        : DateTime(
            (initial.year > currentYear ? initial.year : currentYear) + 100,
            12,
            31,
          );
    _selectedDate = _clampDate(
      DateTime(initial.year, initial.month, initial.day),
    );
    _selectedHour = initial.hour;
    _selectedMinute = initial.minute;
    if (_hasTimeBounds) _clampTime();
    _dateCount = _lastDate.difference(_firstDate).inDays + 1;
  }

  DateTime _clampDate(DateTime date) {
    if (date.isBefore(_firstDate)) return _firstDate;
    if (date.isAfter(_lastDate)) return _lastDate;
    return date;
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  /// Earliest time selectable on [_selectedDate], or null when the whole day
  /// is free.
  DateTime? get _dayFloor {
    final min = widget.minimumDateTime;
    if (min != null && _isSameDay(min, _selectedDate)) return min;
    return null;
  }

  /// Latest time selectable on [_selectedDate], or null when the whole day
  /// is free.
  DateTime? get _dayCeiling {
    final max = widget.maximumDateTime;
    if (max != null && _isSameDay(max, _selectedDate)) return max;
    return null;
  }

  int get _minHour => _dayFloor?.hour ?? 0;

  int get _maxHour => _dayCeiling?.hour ?? 23;

  int get _minMinute {
    final floor = _dayFloor;
    if (floor == null || _selectedHour > floor.hour) return 0;
    return floor.minute;
  }

  int get _maxMinute {
    final ceiling = _dayCeiling;
    if (ceiling == null || _selectedHour < ceiling.hour) return 59;
    return ceiling.minute;
  }

  /// Keeps the selected time inside the bounds of [_selectedDate].
  void _clampTime() {
    _selectedHour = _selectedHour.clamp(_minHour, _maxHour);
    _selectedMinute = _selectedMinute.clamp(_minMinute, _maxMinute);
  }

  void _onDateChanged(int index) {
    setState(() {
      _selectedDate = _firstDate.add(Duration(days: index));
      if (_hasTimeBounds) _clampTime();
    });
  }

  void _onHourChanged(int index) {
    setState(() {
      _selectedHour = _minHour + index;
      _selectedMinute = _selectedMinute.clamp(_minMinute, _maxMinute);
    });
  }

  void _onMinuteChanged(int index) {
    setState(() => _selectedMinute = _minMinute + index);
  }

  void _finish() {
    var value = DateTime(
      _selectedDate.year,
      _selectedDate.month,
      _selectedDate.day,
      _selectedHour,
      _selectedMinute,
    );
    // The wheels already keep the selection in range; this is a safety net
    // for second-level precision, e.g. a start time of 14:37:22.
    final min = widget.minimumDateTime;
    final max = widget.maximumDateTime;
    if (min != null && value.isBefore(min)) value = min;
    if (max != null && value.isAfter(max)) value = max;
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    final wheelTextStyle = Theme.of(context).textTheme.titleLarge!.copyWith(
      color: Theme.of(context).colorScheme.onSurface,
      fontSize: 28,
      fontWeight: FontWeight.w400,
      height: 1,
    );
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 40,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Text(
                      widget.title,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Cancel'),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 264,
                child: Row(
                  children: [
                    Expanded(
                      flex: 6,
                      child: _Wheel(
                        initialItem: _selectedDate.difference(
                          _firstDate,
                        ).inDays,
                        childCount: _dateCount,
                        onSelectedItemChanged: _onDateChanged,
                        itemBuilder: (context, index) {
                          final date = _firstDate.add(Duration(days: index));
                          return Text(
                            _formatWheelDate(date),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: wheelTextStyle,
                          );
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      flex: 2,
                      child: _hasTimeBounds
                          ? _Wheel(
                              // Recreate the wheel whenever the valid range
                              // changes so it starts at the clamped selection.
                              key: ValueKey('hour-$_minHour-$_maxHour'),
                              initialItem: _selectedHour - _minHour,
                              childCount: _maxHour - _minHour + 1,
                              onSelectedItemChanged: _onHourChanged,
                              itemBuilder: (context, index) => Text(
                                _pad(_minHour + index),
                                textAlign: TextAlign.center,
                                style: wheelTextStyle,
                              ),
                            )
                          : _Wheel(
                              initialItem: 24 * 1000 + _selectedHour,
                              onSelectedItemChanged: (index) =>
                                  setState(() => _selectedHour = index % 24),
                              itemBuilder: (context, index) => Text(
                                _pad(index % 24),
                                textAlign: TextAlign.center,
                                style: wheelTextStyle,
                              ),
                            ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: Text(':', style: wheelTextStyle),
                    ),
                    Expanded(
                      flex: 2,
                      child: _hasTimeBounds
                          ? _Wheel(
                              key: ValueKey('minute-$_minMinute-$_maxMinute'),
                              initialItem: _selectedMinute - _minMinute,
                              childCount: _maxMinute - _minMinute + 1,
                              onSelectedItemChanged: _onMinuteChanged,
                              itemBuilder: (context, index) => Text(
                                _pad(_minMinute + index),
                                textAlign: TextAlign.center,
                                style: wheelTextStyle,
                              ),
                            )
                          : _Wheel(
                              initialItem: 60 * 100 + _selectedMinute,
                              onSelectedItemChanged: (index) =>
                                  setState(() => _selectedMinute = index % 60),
                              itemBuilder: (context, index) => Text(
                                _pad(index % 60),
                                textAlign: TextAlign.center,
                                style: wheelTextStyle,
                              ),
                            ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _finish,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  child: const Text('Done'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A single picker wheel that owns its scroll controller.
class _Wheel extends StatefulWidget {
  const _Wheel({
    super.key,
    required this.initialItem,
    required this.onSelectedItemChanged,
    required this.itemBuilder,
    this.childCount,
  });

  /// Item the wheel is centered on when it is first built.
  final int initialItem;
  final ValueChanged<int> onSelectedItemChanged;
  final NullableIndexedWidgetBuilder itemBuilder;

  /// Number of items, or null for an endlessly wrapping wheel.
  final int? childCount;

  @override
  State<_Wheel> createState() => _WheelState();
}

class _WheelState extends State<_Wheel> {
  late final FixedExtentScrollController _controller =
      FixedExtentScrollController(initialItem: widget.initialItem);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Stack(
      alignment: Alignment.center,
      children: [
        IgnorePointer(
          child: Container(
            height: 50,
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        ListWheelScrollView.useDelegate(
          controller: _controller,
          itemExtent: 50,
          diameterRatio: 1.8,
          squeeze: 1.12,
          perspective: 0.002,
          useMagnifier: true,
          magnification: 1.05,
          overAndUnderCenterOpacity: 0.48,
          physics: const FixedExtentScrollPhysics(),
          onSelectedItemChanged: widget.onSelectedItemChanged,
          childDelegate: ListWheelChildBuilderDelegate(
            childCount: widget.childCount,
            builder: (context, index) {
              final item = widget.itemBuilder(context, index);
              return item == null ? null : Center(child: item);
            },
          ),
        ),
      ],
    );
  }
}

String _pad(int value) => value.toString().padLeft(2, '0');

String _formatWheelDate(DateTime date) {
  const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${weekdays[date.weekday - 1]}, ${months[date.month - 1]} ${date.day}';
}
