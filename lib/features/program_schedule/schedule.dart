import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/domain.dart';
import '../../core/repository.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import '../notifications/notifications.dart';

DateTime _calendarEnd(DateTime month) {
  final today = indiaToday();
  final current = month.year == today.year && month.month == today.month;
  // Keep following dates visible when today is near the end of the month.
  return DateTime(month.year, month.month + 1, current ? 31 : 0);
}

final _monthProvider = FutureProvider.autoDispose
    .family<(List<MachineScheduleRow>, List<RowData>?), DateTime>((ref, month) {
      ref.watch(
        revisionsProvider(Dataset.schedule).select((update) => update.value),
      );
      final repository = ref.watch(repositoryProvider);
      final operations = ref.watch(operationsProvider);
      final end = _calendarEnd(month);
      if (operations == null) {
        return repository
            .machineSchedule(month, end)
            .then((rows) => (rows, null));
      }
      return (
        ref.watch(registeredMachinesProvider.future),
        operations.bookings(month, end),
      ).wait.then(
        (data) => (
          <MachineScheduleRow>[
            for (final machine in data.$1)
              (machine: machine, bookedDates: <String>{}),
          ],
          data.$2,
        ),
      );
    });

const _dayWidth = 112.0;
const _rowHeight = 62.0;

class ScheduleScreen extends ConsumerStatefulWidget {
  const ScheduleScreen({super.key, required this.role});
  final StaffRole role;

  @override
  ConsumerState<ScheduleScreen> createState() => _ScheduleState();
}

class _ScheduleState extends ConsumerState<ScheduleScreen> {
  final _openedOn = indiaToday();
  late DateTime month = _monthOf(_openedOn);
  late final _datesController = ScrollController(
    initialScrollOffset: (_openedOn.day - 1) * _dayWidth,
    keepScrollOffset: false,
  );
  final _pending = <int>{};
  int? _jumpDay;

  DateTime _monthOf(DateTime day) => DateTime(day.year, day.month);

  void _selectMonth(DateTime next, {int day = 1}) {
    setState(() {
      month = next;
      _jumpDay = day;
    });
  }

  void _scrollToDayAfterLayout() {
    final day = _jumpDay;
    if (day == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_datesController.hasClients || _jumpDay != day) return;
      _jumpDay = null;
      final position = _datesController.position;
      _datesController.jumpTo(
        ((day - 1) * _dayWidth).clamp(0.0, position.maxScrollExtent),
      );
    });
  }

  Future<void> _changeBooking(
    RowData machine,
    DateTime date,
    bool booked,
    RowData? booking,
  ) async {
    final id = machine['id'] as int;
    if (!_pending.add(id)) return;
    setState(() {});
    try {
      final operations = ref.read(operationsProvider);
      if (operations != null) {
        final admin = widget.role == StaffRole.admin;
        final _BookingChange? change;
        if (admin && booking == null) {
          final approved = await confirm(
            context,
            'Schedule this machine?',
            '${machine['name']} · ${machineDiaLabel(machine)}\n${prettyDate(date)}',
            action: 'Schedule',
          );
          change = approved
              ? (start: date, end: date, remarks: '', cancel: false)
              : null;
        } else {
          change = await showDialog<_BookingChange>(
            context: context,
            builder: (_) => _BookingDialog(
              machine: machine,
              date: date,
              booking: booking,
              simpleDates: admin,
            ),
          );
        }
        if (!mounted || change == null) return;
        if (change.cancel) {
          final confirmed = await confirm(
            context,
            'Cancel this booking?',
            '${machine['name']} · ${prettyDate(change.start)} to ${prettyDate(change.end)}',
            action: 'Cancel booking',
          );
          if (!mounted || !confirmed) return;
        }
        await operations.saveBooking(
          id,
          change.start,
          change.end,
          change.remarks,
          existing: booking,
          cancel: change.cancel,
        );
        if (mounted) {
          ref.invalidate(_monthProvider(month));
          notify(
            context,
            change.cancel ? 'Booking cancelled.' : 'Booking saved.',
          );
        }
        return;
      }
      final approved = await confirm(
        context,
        booked ? 'Make this machine available?' : 'Schedule this machine?',
        '${machine['name']} · ${prettyDate(date)}',
        action: booked ? 'Make available' : 'Schedule',
      );
      if (!mounted || !approved) return;
      final repository = ref.read(repositoryProvider);
      if (booked) {
        await repository.cancelMachineSchedule(id, date);
      } else {
        await repository.scheduleMachine(id, date);
      }
      if (mounted) ref.invalidate(_monthProvider(month));
    } catch (error) {
      if (mounted) notify(context, friendlyError(error));
    } finally {
      if (mounted) setState(() => _pending.remove(id));
    }
  }

  @override
  void dispose() {
    _datesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final result = ref.watch(_monthProvider(month));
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
                onPressed: () =>
                    _selectMonth(DateTime(month.year, month.month - 1)),
                icon: const Icon(Icons.chevron_left),
              ),
              Text(
                DateFormat.yMMMM().format(month),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              IconButton(
                tooltip: 'Next month',
                onPressed: () =>
                    _selectMonth(DateTime(month.year, month.month + 1)),
                icon: const Icon(Icons.chevron_right),
              ),
              TextButton.icon(
                onPressed: () {
                  final today = indiaToday();
                  _selectMonth(_monthOf(today), day: today.day);
                },
                icon: const Icon(Icons.today_outlined),
                label: const Text('Today'),
              ),
            ],
          ),
        ),
        loadView(result, (calendar) {
          final (rows, bookings) = calendar;
          if (rows.isEmpty) return const Notice('No registered machines.');
          _scrollToDayAfterLayout();
          return _calendar(rows, bookings);
        }, () => ref.invalidate(_monthProvider(month))),
        if (widget.role == StaffRole.manager) const RecentScheduleUpdates(),
      ],
    );
  }

  Widget _calendar(List<MachineScheduleRow> rows, List<RowData>? bookings) {
    final theme = Theme.of(context);
    final today = indiaToday();
    final last = _calendarEnd(month);
    final days = [
      for (
        var day = month;
        !day.isAfter(last);
        day = DateTime(day.year, day.month, day.day + 1)
      )
        day,
    ];
    final bookingCells = <(int, String), RowData>{};
    for (final booking in bookings ?? const <RowData>[]) {
      final first = DateTime.parse(booking['start_date'] as String);
      final through = DateTime.parse(booking['end_date'] as String);
      for (
        var day = first.isBefore(month) ? month : first;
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
                color: date == today ? const Color(0xFF254E84) : millBlue,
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
                                  today,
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
    DateTime today,
    bool managed,
    RowData? booking,
  ) {
    final key = isoDate(date);
    final id = row.machine['id'] as int;
    final booked = managed ? booking != null : row.bookedDates.contains(key);
    final enabled =
        (managed || widget.role == StaffRole.manager) &&
        !_pending.contains(id) &&
        !date.isBefore(today);
    final label = booked ? 'Scheduled' : 'Available';
    return _CalendarCell(
      width: _dayWidth,
      child: enabled
          ? Semantics(
              label: '${row.machine['name']}, ${prettyDate(date)}, $label',
              excludeSemantics: false,
              child: TextButton(
                key: ValueKey('schedule-$id-$key'),
                onPressed: () =>
                    _changeBooking(row.machine, date, booked, booking),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ),
                child: ToneBadge(
                  label,
                  booked ? runningGreen : unconfirmedGrey,
                ),
              ),
            )
          : ToneBadge(label, booked ? runningGreen : unconfirmedGrey),
    );
  }
}

typedef _BookingChange = ({
  DateTime start,
  DateTime end,
  String remarks,
  bool cancel,
});

class _BookingDialog extends StatefulWidget {
  const _BookingDialog({
    required this.machine,
    required this.date,
    required this.booking,
    required this.simpleDates,
  });

  final RowData machine;
  final DateTime date;
  final RowData? booking;
  final bool simpleDates;

  @override
  State<_BookingDialog> createState() => _BookingDialogState();
}

class _BookingDialogState extends State<_BookingDialog> {
  late DateTime start = widget.booking == null
      ? widget.date
      : DateTime.parse(widget.booking!['start_date'] as String);
  late DateTime end = widget.booking == null
      ? widget.date
      : DateTime.parse(widget.booking!['end_date'] as String);
  late final savedRemarks = widget.booking?['remarks'] as String? ?? '';
  late final remarks = widget.simpleDates
      ? null
      : TextEditingController(text: savedRemarks);
  late final dateRange = !widget.simpleDates || start != end;

  @override
  void dispose() {
    remarks?.dispose();
    super.dispose();
  }

  void finish({bool cancel = false}) => Navigator.pop<_BookingChange>(context, (
    start: start,
    end: end,
    remarks: remarks?.text.trim() ?? savedRemarks,
    cancel: cancel,
  ));

  @override
  Widget build(BuildContext context) {
    final today = indiaToday();
    final editing = widget.booking != null;
    final noteController = remarks;
    return AlertDialog(
      title: Text(editing ? 'Edit booking' : 'Schedule machine'),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 380,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 12,
            children: [
              Text(
                '${widget.machine['name']} · ${machineDiaLabel(widget.machine)}',
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  DateField(
                    dateRange ? 'From' : 'Date',
                    start,
                    (date) => setState(() {
                      start = date;
                      if (!dateRange || end.isBefore(date)) end = date;
                    }),
                    first: start.isBefore(today) ? start : today,
                  ),
                  if (dateRange)
                    DateField(
                      'To',
                      end,
                      (date) => setState(() => end = date),
                      first: start.isBefore(today) ? today : start,
                    ),
                ],
              ),
              if (noteController != null)
                TextField(
                  controller: noteController,
                  maxLength: 360,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'Remarks'),
                ),
            ],
          ),
        ),
      ),
      actions: [
        if (editing)
          TextButton(
            onPressed: () {
              final booking = widget.booking!;
              start = DateTime.parse(booking['start_date'] as String);
              end = DateTime.parse(booking['end_date'] as String);
              finish(cancel: true);
            },
            child: const Text('Cancel booking'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        FilledButton(
          onPressed: finish,
          child: Text(editing ? 'Save changes' : 'Schedule'),
        ),
      ],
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
