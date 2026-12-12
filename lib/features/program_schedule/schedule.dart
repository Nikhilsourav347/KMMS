import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/domain.dart';
import '../../core/repository.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../notifications/notifications.dart';

typedef _CalendarRange = ({DateTime today, DateTime first, DateTime last});
typedef _CalendarData = ({
  List<MachineScheduleRow> machines,
  List<RowData>? bookings,
  List<RowData> todayBookings,
});

final _monthProvider = FutureProvider.autoDispose
    .family<_CalendarData, _CalendarRange>((ref, range) async {
      ref.watch(
        revisionsProvider(Dataset.schedule).select((update) => update.value),
      );
      final repository = ref.watch(repositoryProvider);
      final operations = ref.watch(operationsProvider);
      final (:today, :first, :last) = range;
      final futureMonth = first != today;
      if (operations == null) {
        final (monthRows, todayRows) = await (
          repository.machineSchedule(first, last),
          futureMonth
              ? repository.machineSchedule(today, today)
              : Future.value(<MachineScheduleRow>[]),
        ).wait;
        final todayKey = isoDate(today);
        final bookedToday = {
          for (final row in todayRows)
            if (row.bookedDates.contains(todayKey)) row.machine['id'],
        };
        return (
          machines: [
            for (final row in monthRows)
              (
                machine: row.machine,
                bookedDates: {
                  ...row.bookedDates,
                  if (bookedToday.contains(row.machine['id'])) todayKey,
                },
              ),
          ]..sort((a, b) => compareMachineDias(a.machine, b.machine)),
          bookings: null,
          todayBookings: const <RowData>[],
        );
      }
      final (machines, bookings, todayBookings) = await (
        ref.watch(registeredMachinesProvider.future),
        operations.bookings(first, last),
        futureMonth
            ? operations.bookings(today, today)
            : Future.value(<RowData>[]),
      ).wait;
      return (
        machines: [
          for (final machine in machines)
            (machine: machine, bookedDates: <String>{}),
        ],
        bookings: bookings,
        todayBookings: todayBookings,
      );
    });

const _dayWidth = 112.0;
const _rowHeight = 62.0;

class ScheduleScreen extends ConsumerStatefulWidget {
  const ScheduleScreen({
    super.key,
    required this.role,
    this.now = DateTime.now,
  });
  final StaffRole role;
  final DateTime Function() now;

  @override
  ConsumerState<ScheduleScreen> createState() => _ScheduleState();
}

class _ScheduleState extends ConsumerState<ScheduleScreen> {
  late DateTime _today;
  late DateTime _month;
  late final AppLifecycleListener _lifecycle;
  Timer? _midnight;
  final _datesController = ScrollController(keepScrollOffset: false);
  final _pending = <int, ({DateTime date, bool booked})>{};

  DateTime _monthOf(DateTime day) => DateTime(day.year, day.month);

  _CalendarRange get _range {
    final current = _month == _monthOf(_today);
    return (
      today: _today,
      first: current ? _today : _month,
      // Keep future dates visible close to the end of the current month.
      last: DateTime(_month.year, _month.month + 1, current ? 31 : 0),
    );
  }

  @override
  void initState() {
    super.initState();
    _today = plainDate(indiaTime(widget.now()));
    _month = _monthOf(_today);
    _refreshDate();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        _refreshDate();
        ref.invalidate(_monthProvider(_range));
      },
    );
  }

  void _refreshDate() {
    final time = indiaTime(widget.now());
    final today = plainDate(time);
    final midnight = DateTime.utc(time.year, time.month, time.day + 1);
    _midnight?.cancel();
    _midnight = Timer(midnight.difference(time), _refreshDate);
    if (_today == today) return;
    final followsToday = _month == _monthOf(_today);
    setState(() {
      _today = today;
      if (followsToday || _month.isBefore(_monthOf(today))) {
        _month = _monthOf(today);
      }
    });
    if (_datesController.hasClients && _month == _monthOf(today)) {
      _datesController.jumpTo(0);
    }
  }

  void _selectMonth(DateTime next) {
    _refreshDate();
    final current = _monthOf(_today);
    setState(() => _month = next.isBefore(current) ? current : next);
    if (_datesController.hasClients) _datesController.jumpTo(0);
  }

  Future<void> _changeBooking(
    RowData machine,
    DateTime date,
    bool booked,
    RowData? booking,
  ) async {
    final id = machine['id'] as int;
    _refreshDate();
    if (date.isBefore(_today) || _pending.containsKey(id)) return;
    setState(() => _pending[id] = (date: date, booked: !booked));
    try {
      final operations = ref.read(operationsProvider);
      if (operations != null) {
        await operations.saveBooking(
          id,
          date,
          date,
          '',
          existing: booking,
          cancel: booked,
        );
      } else {
        final repository = ref.read(repositoryProvider);
        if (booked) {
          await repository.cancelMachineSchedule(id, date);
        } else {
          await repository.scheduleMachine(id, date);
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() => _pending.remove(id));
        notify(context, friendlyError(error));
        ref.invalidate(_monthProvider(_range));
      }
      return;
    }

    if (!mounted) return;
    final provider = _monthProvider(_range);
    final subscription = ref.listenManual(provider, (_, _) {});
    try {
      // Realtime only invalidates the snapshot. Keep the optimistic cell until
      // a read started after the write replaces any earlier in-flight read.
      ref.invalidate(provider);
      await ref.read(provider.future);
    } catch (_) {
      // The calendar's retry state handles a failed read after a saved write.
    } finally {
      subscription.close();
    }
    if (mounted) setState(() => _pending.remove(id));
  }

  @override
  void dispose() {
    _midnight?.cancel();
    _lifecycle.dispose();
    _datesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      revisionsProvider(Dataset.schedule).select((update) => update.value),
      (_, _) => _refreshDate(),
    );
    final range = _range;
    final provider = _monthProvider(range);
    final result = ref.watch(provider);
    return PageBody(
      children: [
        const SectionTitle('Machine Schedule'),
        Panel(
          padding: const EdgeInsets.all(10),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IconButton(
                tooltip: 'Previous month',
                onPressed: _month == _monthOf(_today)
                    ? null
                    : () =>
                          _selectMonth(DateTime(_month.year, _month.month - 1)),
                icon: const Icon(Icons.chevron_left),
              ),
              Text(
                DateFormat.yMMMM().format(_month),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              IconButton(
                tooltip: 'Next month',
                onPressed: () =>
                    _selectMonth(DateTime(_month.year, _month.month + 1)),
                icon: const Icon(Icons.chevron_right),
              ),
              TextButton.icon(
                onPressed: () =>
                    _selectMonth(_monthOf(plainDate(indiaTime(widget.now())))),
                icon: const Icon(Icons.today_outlined),
                label: const Text('Today'),
              ),
            ],
          ),
        ),
        loadView(result, (calendar) {
          if (calendar.machines.isEmpty) {
            return const Notice('No registered machines.');
          }
          return _calendar(calendar, range);
        }, () => ref.invalidate(provider)),
        if (widget.role == StaffRole.manager) const RecentScheduleUpdates(),
      ],
    );
  }

  Widget _calendar(_CalendarData calendar, _CalendarRange range) {
    final theme = Theme.of(context);
    final (machines: rows, :bookings, :todayBookings) = calendar;
    final (:today, :first, :last) = range;
    final days = [
      if (first != today) today,
      for (
        var day = first;
        !day.isAfter(last);
        day = DateTime(day.year, day.month, day.day + 1)
      )
        day,
    ];
    final bookingCells = <(int, String), RowData>{
      for (final booking in todayBookings)
        (booking['machine_id'] as int, isoDate(today)): booking,
    };
    for (final booking in bookings ?? const <RowData>[]) {
      final start = DateTime.parse(booking['start_date'] as String);
      final through = DateTime.parse(booking['end_date'] as String);
      for (
        var day = start.isBefore(first) ? first : start;
        !day.isAfter(last) && !day.isAfter(through);
        day = DateTime(day.year, day.month, day.day + 1)
      ) {
        bookingCells[(booking['machine_id'] as int, isoDate(day))] = booking;
      }
    }
    return Card(
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final machineWidth = constraints.maxWidth < 465 ? 108.0 : 148.0;
          Widget header(String title, double width, {DateTime? date}) =>
              _CalendarCell(
                key: date == null
                    ? null
                    : ValueKey('schedule-date-${isoDate(date)}'),
                width: width,
                color: date == _today ? const Color(0xFF254E84) : millBlue,
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Column(
                children: [
                  header('Machine / DIA', machineWidth),
                  for (final row in rows)
                    _CalendarCell(
                      width: machineWidth,
                      color: theme.colorScheme.surfaceContainerLow,
                      child: Tooltip(
                        message:
                            '${row.machine['name']} · ${machineDiaLabel(row.machine)}',
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                row.machine['name'] as String,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelLarge,
                              ),
                              Text(
                                machineDiaLabel(row.machine),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              Expanded(
                child: Scrollbar(
                  controller: _datesController,
                  thumbVisibility: true,
                  child: SingleChildScrollView(
                    controller: _datesController,
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            for (final date in days)
                              header(
                                DateFormat('EEE dd MMM').format(date),
                                _dayWidth,
                                date: date,
                              ),
                          ],
                        ),
                        for (final row in rows)
                          Row(
                            children: [
                              for (final date in days)
                                _bookingCell(
                                  row,
                                  date,
                                  bookings != null,
                                  bookingCells[(
                                    row.machine['id'] as int,
                                    isoDate(date),
                                  )],
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _bookingCell(
    MachineScheduleRow row,
    DateTime date,
    bool managed,
    RowData? booking,
  ) {
    final key = isoDate(date);
    final id = row.machine['id'] as int;
    final pending = _pending[id];
    final booked = pending?.date == date
        ? pending!.booked
        : managed
        ? booking != null
        : row.bookedDates.contains(key);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final (background, foreground) = switch ((dark, booked)) {
      (false, false) => (const Color(0xFFEAF1FC), const Color(0xFF3568A8)),
      (false, true) => (const Color(0xFFDCFCE7), const Color(0xFF15803D)),
      (true, false) => (const Color(0xFF1B3454), const Color(0xFFA9CBFF)),
      (true, true) => (const Color(0xFF153B28), const Color(0xFF91E6AD)),
    };
    final label = booked ? 'Scheduled' : 'Available';
    return _CalendarCell(
      width: _dayWidth,
      color: background,
      child: SizedBox.expand(
        child: Semantics(
          label: '${row.machine['name']}, ${prettyDate(date)}',
          child: TextButton(
            key: ValueKey('schedule-$id-$key'),
            onPressed: pending == null
                ? () => _changeBooking(row.machine, date, booked, booking)
                : null,
            style: TextButton.styleFrom(
              foregroundColor: foreground,
              disabledForegroundColor: foreground,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              shape: const RoundedRectangleBorder(),
            ),
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ),
    );
  }
}

class _CalendarCell extends StatelessWidget {
  const _CalendarCell({
    super.key,
    required this.width,
    required this.child,
    this.color,
  });
  final double width;
  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: _rowHeight,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: color,
      border: Border(
        bottom: BorderSide(color: Theme.of(context).dividerColor),
        right: BorderSide(color: Theme.of(context).dividerColor),
      ),
    ),
    child: child,
  );
}
