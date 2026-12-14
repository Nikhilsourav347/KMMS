import 'dart:typed_data';
import 'dart:async';
import 'dart:convert' show utf8;

import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart'
    show CupertinoPicker, CupertinoPickerDefaultSelectionOverlay;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../core/auth.dart';
import '../../core/domain.dart';
import '../../core/repository.dart';
import '../../core/widgets.dart';
import '../../core/theme.dart';
import 'operator_photo.dart';

part 'operator_dashboard.dart';
part 'operator_history.dart';

typedef _Scope = ({DateTime? date, Shift? shift});

final _workspace = FutureProvider.autoDispose.family<RowData, _Scope>((
  ref,
  scope,
) {
  ref.watch(
    revisionsProvider(Dataset.operators).select((value) => value.value),
  );
  ref.watch(
    revisionsProvider(Dataset.production).select((value) => value.value),
  );
  final operations = ref.watch(operatorOperationsProvider);
  if (operations == null) {
    throw const MillError('Operator services are unavailable.');
  }
  Timer? boundary;
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    boundary?.cancel();
  });
  return operations
      .operatorWorkspace(date: scope.date, shift: scope.shift)
      .then((data) {
        if (disposed) return data;
        final now =
            DateTime.tryParse('${data['server_now']}') ??
            DateTime.now().toUtc();
        final next = [
          for (final row in rows(data['assignments']))
            for (final key in ['scheduled_start', 'scheduled_end'])
              if (DateTime.tryParse('${row[key]}') case final time?)
                if (row['ended_at'] == null && time.isAfter(now)) time,
        ]..sort();
        if (next.isNotEmpty) {
          boundary = Timer(
            next.first.difference(now) + const Duration(milliseconds: 100),
            ref.invalidateSelf,
          );
        }
        return data;
      });
});

String _id(RowData row) => row['id'] as String;
String _date(RowData row) => (row['date'] ?? row['production_date']) as String;
bool _enabled(RowData row) =>
    row['enabled'] != false && row['disabled_at'] == null;
bool _editable(RowData roll) =>
    roll['editable'] as bool? ??
    const ['open', 'draft', 'returned', 'correction'].contains(roll['state']);
bool _active(RowData row) =>
    row['active'] as bool? ??
    (row['ended_at'] == null &&
        DateTime.tryParse(
              '${row['scheduled_start']}',
            )?.isAfter(DateTime.now()) !=
            true &&
        DateTime.tryParse('${row['scheduled_end']}')?.isAfter(DateTime.now()) !=
            false);
String _rollTime(RowData row) => row['created_at'] == null
    ? 'Not recorded'
    : DateFormat(
        'h:mm a',
      ).format(indiaTime(DateTime.parse('${row['created_at']}')));
String _sessionTime(Object? value) => dbTimeLabel(value);
bool _awaiting(RowData submission) =>
    const ['submitted', 'pending'].contains(submission['state']);
String _machine(RowData row) =>
    'DIA ${row['dia']} · ${row['machine_name'] ?? row['name']}';
String _shift(RowData row) => Shift.values.byName(row['shift'] as String).label;
int _weight(Iterable<RowData> rolls) =>
    rolls.fold(0, (sum, roll) => sum + grams(roll['weight_kg']));

Widget _table(
  List<String> columns,
  List<List<Widget>> records, {
  ValueChanged<int>? onSelect,
}) => SingleChildScrollView(
  scrollDirection: Axis.horizontal,
  child: DataTable(
    showCheckboxColumn: false,
    headingRowHeight: 44,
    dataRowMinHeight: 48,
    dataRowMaxHeight: 76,
    columnSpacing: 22,
    columns: [for (final label in columns) DataColumn(label: Text(label))],
    rows: [
      for (final (index, record) in records.indexed)
        DataRow(
          onSelectChanged: onSelect == null ? null : (_) => onSelect(index),
          cells: [for (final cell in record) DataCell(cell)],
        ),
    ],
  ),
);

Widget _rollDetailsTable(List<RowData> rolls) => _table(
  ['Roll No.', 'Weight (kg)', 'Entry Date & Time'],
  [
    for (final roll in rolls)
      [
        Text('${roll['roll_number']}'),
        Text(kg(grams(roll['weight_kg']))),
        Text(
          roll['created_at'] == null
              ? 'Not recorded'
              : dbTimeLabel(roll['created_at']),
        ),
      ],
  ],
);
Widget _approvalCalculation(RowData assignment, int weight) {
  final produced = grams(assignment['produced_kg']);
  final ordered = grams(
    assignment['current_ordered_kg'] ?? assignment['ordered_kg'],
  );
  final after = produced + weight;
  final fields = <(String, int)>[
    ('Ordered Quantity', ordered),
    ('Cumulative Production Before Approval', produced),
    ('Operator Submitted Production', weight),
    ('Cumulative Production After Approval', after),
    (
      'Remaining Quantity After Approval',
      ordered > after ? ordered - after : 0,
    ),
    if (after > ordered) ('Excess Production', after - ordered),
  ];
  return Builder(
    builder: (context) => Table(
      columnWidths: const {0: FlexColumnWidth(2), 1: FlexColumnWidth()},
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      border: TableBorder(
        horizontalInside: BorderSide(color: Theme.of(context).dividerColor),
      ),
      children: [
        TableRow(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
          ),
          children: [
            for (final label in ['Particulars', 'Quantity'])
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text(
                  label,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
          ],
        ),
        for (final field in fields)
          TableRow(
            children: [
              Padding(padding: const EdgeInsets.all(8), child: Text(field.$1)),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text('${kg(field.$2)} kg', textAlign: TextAlign.right),
              ),
            ],
          ),
      ],
    ),
  );
}

Widget _jobDetails(RowData row) => Panel(
  padding: const EdgeInsets.all(14),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 5,
    children: [
      Text(
        'DIA ${row['dia']}',
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
      ),
      for (final field in <(String, Object?)>[
        ('Job Number', row['job_number']),
        ('Party Name', row['party']),
        ('Design', row['specification']),
        ('Loop Length', row['loop_length']),
        ('Yarn Details', row['yarn']),
        ('Ordered Quantity', '${kg(grams(row['ordered_kg']))} kg'),
        if (row['remarks']?.toString().trim().isNotEmpty == true)
          ('Remarks', row['remarks']),
        if (row.containsKey('scheduled_start'))
          ('Assignment Start Time', _sessionTime(row['scheduled_start'])),
        if (row.containsKey('scheduled_end'))
          ('Assignment End Time', _sessionTime(row['scheduled_end'])),
        if (row['ended_at'] != null)
          ('Actual Session End Time', _sessionTime(row['ended_at'])),
      ])
        Text('${field.$1}: ${cellText(field.$2)}'),
    ],
  ),
);

Future<void> _credentials(
  BuildContext context,
  RowData credentials, {
  bool created = false,
}) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(created ? 'Operator Account Created' : 'Operator Credentials'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 12,
      children: [
        Row(
          children: [
            Expanded(
              child: SelectableText('Mobile Login: ${credentials['login']}'),
            ),
            IconButton(
              tooltip: 'Copy mobile login',
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(text: '${credentials['login']}'),
                );
                if (context.mounted) notify(context, 'Mobile login copied.');
              },
              icon: const Icon(Icons.copy_outlined),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: SelectableText('Password: ${credentials['password']}'),
            ),
            IconButton(
              tooltip: 'Copy operator password',
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(text: '${credentials['password']}'),
                );
                if (context.mounted) {
                  notify(context, 'Operator password copied.');
                }
              },
              icon: const Icon(Icons.copy_outlined),
            ),
          ],
        ),
        const Text(
          'Give these credentials to the operator. The password is shown only now.',
        ),
        if (credentials['photo_warning'] case final String warning?)
          Text(warning),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
    ],
  ),
);

class OperatorManagementScreen extends ConsumerStatefulWidget {
  const OperatorManagementScreen({super.key, required this.role});
  final StaffRole role;
  @override
  ConsumerState<OperatorManagementScreen> createState() => _ManagementState();
}

class _ManagementState extends ConsumerState<OperatorManagementScreen> {
  DateTime date = ShiftWindow.at(DateTime.now()).date;
  Shift shift = ShiftWindow.at(DateTime.now()).shift;
  int section = 0;
  DateTime? approvalDate;
  Shift? approvalShift;
  bool busy = false;
  bool get manager => widget.role == StaffRole.manager;

  Future<void> _run(Future<void> Function(OperatorOperations) action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action(ref.read(operatorOperationsProvider)!);
      if (mounted) ref.invalidate(_workspace);
    } catch (error) {
      if (mounted) notify(context, friendlyError(error));
    } finally {
      if (mounted) {
        ref.invalidate(_workspace);
        setState(() => busy = false);
      }
    }
  }

  Future<void> _operator([RowData? operator]) async {
    final credentials = await showDialog<RowData>(
      context: context,
      builder: (_) => _OperatorForm(
        operations: ref.read(operatorOperationsProvider)!,
        operator: operator,
      ),
    );
    if (!mounted) return;
    ref.invalidate(_workspace);
    if (credentials?['password'] != null) {
      await _credentials(context, credentials!, created: true);
    }
  }

  Future<void> _assignment(RowData data, [RowData? assignment]) =>
      showDialog<void>(
        context: context,
        builder: (_) => _AssignmentForm(
          data: data,
          date: date,
          shift: shift,
          existing: assignment,
          operations: ref.read(operatorOperationsProvider)!,
          onSaved: () => ref.invalidate(_workspace),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(_workspace((date: null, shift: null)));
    return PageBody(
      children: [
        if (manager)
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              onPressed: busy ? null : () => _operator(),
              icon: const Icon(Icons.person_add_alt_1),
              label: const Text('Add Operator'),
            ),
          ),
        if (manager)
          _OperatorSections(
            selected: section,
            pending: state.value == null
                ? null
                : rows(
                    state.value!['submissions'],
                  ).where(_awaiting).map(_id).toSet().length,
            onSelected: (value) => setState(() => section = value),
          ),
        if (manager && section == 0)
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              DateField(
                'Production Date',
                date,
                busy ? null : (value) => setState(() => date = value),
              ),
              SegmentedButton<Shift>(
                segments: [
                  for (final value in Shift.values)
                    ButtonSegment(value: value, label: Text(value.label)),
                ],
                selected: {shift},
                onSelectionChanged: busy
                    ? null
                    : (values) => setState(() => shift = values.single),
              ),
            ],
          ),
        if (manager && section == 2)
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              DateField(
                approvalDate == null ? 'All Dates' : 'Production Date',
                approvalDate,
                busy ? null : (value) => setState(() => approvalDate = value),
              ),
              if (approvalDate != null)
                TextButton(
                  onPressed: busy
                      ? null
                      : () => setState(() => approvalDate = null),
                  child: const Text('All Dates'),
                ),
              SearchPicker(
                label: 'Approval Shift',
                value: approvalShift?.name ?? 'all',
                enabled: !busy,
                options: {
                  'all': 'All Shifts',
                  for (final value in Shift.values) value.name: value.label,
                },
                onChanged: (value) => setState(
                  () => approvalShift = value == 'all'
                      ? null
                      : Shift.values.byName(value!),
                ),
              ),
            ],
          ),
        if (manager && section == 3)
          const _ApprovalHistory()
        else
          loadView(state, (data) {
            if (!manager) return _assignments(data);
            return switch (section) {
              0 => _assignments(data),
              1 => _operators(data),
              _ => _approvals(data),
            };
          }, () => ref.invalidate(_workspace((date: null, shift: null)))),
      ],
    );
  }

  Widget _assignments(RowData data) {
    final assignments = rows(data['assignments'])
        .where(
          (row) =>
              !manager ||
              (_date(row) == isoDate(date) && row['shift'] == shift.name),
        )
        .toList();
    final active = assignments.where(_active).toList();
    final future = assignments
        .where((row) => row['ended_at'] == null && !_active(row))
        .toList();
    final history = assignments
        .where((row) => row['ended_at'] != null)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (manager)
          _AssignmentForm(
            key: ValueKey((date, shift)),
            data: data,
            date: date,
            shift: shift,
            operations: ref.read(operatorOperationsProvider)!,
            onSaved: () => ref.invalidate(_workspace),
            inline: true,
          ),
        Text(
          manager ? 'Active Assignments' : 'Live Operator Assignments',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        if (active.isEmpty)
          const Notice('No active machine assignments.')
        else
          Panel(
            padding: const EdgeInsets.all(4),
            child: _table(
              manager
                  ? [
                      'Operator',
                      'DIA',
                      'Job No.',
                      'Start Time',
                      'End Time',
                      'Action',
                    ]
                  : [
                      'Operator Name',
                      'Mobile Number',
                      'Machine / DIA',
                      'Job No.',
                      'Party Name',
                      'Shift',
                      'Machine Status',
                    ],
              [
                for (final assignment in active)
                  [
                    TextButton(
                      onPressed: () => manager
                          ? _monitor(_id(assignment))
                          : _inspect(data, assignment['operator_id'] as String),
                      child: Text(cellText(assignment['operator_name'])),
                    ),
                    if (!manager) Text(cellText(assignment['mobile'])),
                    Text(
                      manager
                          ? 'DIA ${assignment['dia']}'
                          : _machine(assignment),
                    ),
                    Text(cellText(assignment['job_number'])),
                    if (manager) ...[
                      Text(_sessionTime(assignment['scheduled_start'])),
                      Text(_sessionTime(assignment['scheduled_end'])),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton(
                            onPressed: busy
                                ? null
                                : () => _run(
                                    (api) => api.endOperatorAssignment(
                                      _id(assignment),
                                    ),
                                  ),
                            child: const Text('End Session'),
                          ),
                          IconButton(
                            tooltip: 'Correct Assignment',
                            onPressed: busy
                                ? null
                                : () => _assignment(data, assignment),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                        ],
                      ),
                    ] else ...[
                      Text(cellText(assignment['party'])),
                      Text(_shift(assignment)),
                      Text(
                        assignment['machine_running'] == true
                            ? 'Running'
                            : 'Stopped',
                      ),
                    ],
                  ],
              ],
              onSelect: manager
                  ? (index) => _monitor(_id(active[index]))
                  : null,
            ),
          ),
        if (manager && future.isNotEmpty)
          ExpansionTile(
            title: const Text('Scheduled Assignments'),
            children: [
              for (final assignment in future)
                ListTile(
                  title: Text(
                    '${assignment['operator_name']} · DIA ${assignment['dia']} · Job ${assignment['job_number']}',
                  ),
                  subtitle: Text(
                    '${_sessionTime(assignment['scheduled_start'])} to ${_sessionTime(assignment['scheduled_end'])}',
                  ),
                  onTap: () => _assignment(data, assignment),
                ),
            ],
          ),
        if (manager)
          ExpansionTile(
            title: const Text('Assignment History'),
            children: [
              if (history.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('No ended assignments for this date and shift.'),
                )
              else
                _table(
                  [
                    'Date',
                    'Shift',
                    'Operator',
                    'DIA',
                    'Job No.',
                    'Start Time',
                    'End Time',
                    'Total Rolls',
                    'Production',
                    'Action',
                  ],
                  [
                    for (final assignment in history)
                      [
                        Text(dbDateLabel(_date(assignment))),
                        Text(_shift(assignment)),
                        Text(cellText(assignment['operator_name'])),
                        Text('DIA ${assignment['dia']}'),
                        Text(cellText(assignment['job_number'])),
                        Text(_sessionTime(assignment['scheduled_start'])),
                        Text(_sessionTime(assignment['ended_at'])),
                        Text(
                          '${assignment['total_rolls'] ?? rows(data['rolls']).where((r) => r['assignment_id'] == _id(assignment)).length}',
                        ),
                        Text('${kg(grams(assignment['approved_kg']))} kg'),
                        TextButton(
                          onPressed: () =>
                              _workDetails(context, assignment, data),
                          child: const Text('View Details'),
                        ),
                      ],
                  ],
                ),
            ],
          ),
        if (!manager)
          ExpansionTile(
            title: const Text('Operator Profiles'),
            children: [_operators(data)],
          ),
      ],
    );
  }

  Future<void> _monitor(String assignmentId) => showDialog<void>(
    context: context,
    builder: (_) => _AssignmentMonitor(assignmentId: assignmentId),
  );

  Future<void> _inspect(RowData data, String operatorId) async {
    final operator = rows(
      data['operators'],
    ).where((row) => _id(row) == operatorId).firstOrNull;
    if (operator == null) return;
    final assignments = rows(
      data['assignments'],
    ).where((row) => row['operator_id'] == operatorId && _active(row)).toList();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(cellText(operator['full_name'] ?? operator['name'])),
        content: SizedBox(
          width: 600,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                _OperatorAvatar(operator: operator),
                Text('Mobile Number: ${operator['phone']}'),
                if (operator['details']?.toString().isNotEmpty == true)
                  Text('Additional Details: ${operator['details']}'),
                Text(
                  'Account Status: ${_enabled(operator) ? 'Active' : 'Disabled'}',
                ),
                Text(
                  'Current Shift: ${assignments.isEmpty ? 'Not assigned' : assignments.map(_shift).toSet().join(', ')}',
                ),
                if (assignments.isEmpty)
                  const Text('No active machine assignments.'),
                for (final assignment in assignments) ...[
                  Text(_machine(assignment)),
                  _jobDetails(assignment),
                  Text(
                    'Machine Status: ${assignment['machine_running'] == true ? 'Running' : 'Stopped'}',
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              _workHistory(context, operator);
            },
            child: const Text('View Work History'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _operators(RowData data) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      if (rows(data['operators']).isEmpty)
        const Notice('No operators have been registered.'),
      for (final operator in rows(data['operators']))
        Panel(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              _OperatorAvatar(operator: operator),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 3,
                  children: [
                    Text(
                      cellText(operator['full_name'] ?? operator['name']),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(cellText(operator['phone'])),
                    if (!_enabled(operator)) const Text('Account disabled'),
                  ],
                ),
              ),
              if (manager)
                PopupMenuButton<String>(
                  enabled: !busy,
                  onSelected: (value) async {
                    if (value == 'edit') {
                      await _operator(operator);
                      return;
                    }
                    if (value == 'history') {
                      await _workHistory(context, operator);
                      return;
                    }
                    if (value == 'access') {
                      await _run(
                        (api) => api.saveOperator(
                          operator: operator,
                          name: cellText(
                            operator['full_name'] ?? operator['name'],
                          ),
                          phone: operator['phone'] as String,
                          details: operator['details'] as String? ?? '',
                          enabled: !_enabled(operator),
                        ),
                      );
                      return;
                    }
                    if (await confirm(
                      context,
                      'Reset operator password?',
                      'A new password will be generated for this operator.',
                      action: 'Reset Password',
                    )) {
                      await _run((api) async {
                        final credentials = await api.resetOperatorPassword(
                          _id(operator),
                        );
                        if (mounted) await _credentials(context, credentials);
                      });
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'edit', child: Text('Edit Operator')),
                    PopupMenuItem(
                      value: 'password',
                      child: Text('Reset Password'),
                    ),
                    PopupMenuItem(
                      value: 'access',
                      child: Text(
                        _enabled(operator)
                            ? 'Disable Account'
                            : 'Enable Account',
                      ),
                    ),
                    const PopupMenuItem(
                      value: 'history',
                      child: Text('View Work History'),
                    ),
                  ],
                )
              else
                Flexible(
                  child: Wrap(
                    children: [
                      TextButton(
                        onPressed: () => _inspect(data, _id(operator)),
                        child: const Text('View Details'),
                      ),
                      TextButton(
                        onPressed: () => _workHistory(context, operator),
                        child: const Text('View Work History'),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
    ],
  );

  Widget _approvals(RowData data) {
    final submissions = rows(data['submissions'])
        .where(
          (row) =>
              _awaiting(row) &&
              (approvalDate == null || _date(row) == isoDate(approvalDate!)) &&
              (approvalShift == null || row['shift'] == approvalShift!.name),
        )
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Text(
          'Awaiting Approval: ${submissions.length}',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        if (submissions.isEmpty)
          const Notice('No submissions awaiting approval.'),
        for (final submission in submissions)
          Builder(
            builder: (context) {
              final assignment = rows(data['assignments'])
                  .where((row) => _id(row) == submission['assignment_id'])
                  .firstOrNull;
              if (assignment == null) return const SizedBox.shrink();
              final rolls = rows(submission['rolls']);
              final weight = _weight(rolls);
              return Panel(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 10,
                  children: [
                    Text(
                      cellText(assignment['operator_name']),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    Text(
                      '${_machine(assignment)} · Job ${assignment['job_number']}',
                    ),
                    Text('Party Name: ${assignment['party']}'),
                    Text(
                      '${dbDateLabel(_date(assignment))} · ${_shift(assignment)} Shift',
                    ),
                    Text(
                      'Assignment Start Time: ${_sessionTime(assignment['scheduled_start'])}',
                    ),
                    if (assignment['ended_at'] != null)
                      Text(
                        'Actual End Time: ${_sessionTime(assignment['ended_at'])}',
                      ),
                    Text('Total Submitted Rolls: ${rolls.length}'),
                    Text('Total Submitted Roll Weight: ${kg(weight)} kg'),
                    Text(
                      'Submission Time: ${dbTimeLabel(submission['submitted_at'] ?? submission['created_at'])}',
                    ),
                    _approvalCalculation(assignment, weight),
                    ExpansionTile(
                      title: const Text('View Roll Details'),
                      children: [_rollDetailsTable(rolls)],
                    ),
                    OutlinedButton(
                      onPressed: busy
                          ? null
                          : () async {
                              final message = await _correction(context);
                              if (message != null) {
                                await _run(
                                  (api) => api.reviewRolls(
                                    submissionId: _id(submission),
                                    approve: false,
                                    message: message,
                                  ),
                                );
                              }
                            },
                      child: const Text('Request Correction'),
                    ),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () => _run((api) async {
                              final fresh = await api.operatorWorkspace();
                              final request = rows(fresh['submissions'])
                                  .where((row) => _id(row) == _id(submission))
                                  .firstOrNull;
                              final current = rows(fresh['assignments'])
                                  .where(
                                    (row) =>
                                        _id(row) == submission['assignment_id'],
                                  )
                                  .firstOrNull;
                              if (request == null ||
                                  current == null ||
                                  !_awaiting(request)) {
                                throw const MillError(
                                  'This submission was already reviewed.',
                                );
                              }
                              if (!context.mounted) return;
                              final confirmed = await showDialog<bool>(
                                context: context,
                                builder: (dialogContext) => AlertDialog(
                                  title: const Text('Approve Production?'),
                                  content: SizedBox(
                                    width: 500,
                                    child: SingleChildScrollView(
                                      child: _approvalCalculation(
                                        current,
                                        _weight(rows(request['rolls'])),
                                      ),
                                    ),
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () =>
                                          Navigator.pop(dialogContext, false),
                                      child: const Text('Cancel'),
                                    ),
                                    FilledButton(
                                      onPressed: () =>
                                          Navigator.pop(dialogContext, true),
                                      child: const Text('Confirm Approval'),
                                    ),
                                  ],
                                ),
                              );
                              if (confirmed != true) return;
                              await api.reviewRolls(
                                submissionId: _id(request),
                                approve: true,
                                expectedSubmission: request,
                                expectedProduction: grams(
                                  current['produced_kg'],
                                ),
                              );
                              final refreshed = await api.operatorWorkspace();
                              final receipt = rows(refreshed['submissions'])
                                  .where((row) => _id(row) == _id(request))
                                  .firstOrNull;
                              if (context.mounted && receipt != null) {
                                await _approvalDetails(
                                  context,
                                  receipt,
                                  title: 'Production Approved Successfully',
                                );
                              }
                            }),
                      child: const Text('Approve Production'),
                    ),
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}

class _AssignmentMonitor extends ConsumerWidget {
  const _AssignmentMonitor({required this.assignmentId});
  final String assignmentId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = _workspace((date: null, shift: null));
    final state = ref.watch(provider);
    return AlertDialog(
      title: const Text('Live Roll Monitoring'),
      content: SizedBox(
        width: 580,
        child: SingleChildScrollView(
          child: loadView(state, (data) {
            final assignment = rows(
              data['assignments'],
            ).where((row) => _id(row) == assignmentId).firstOrNull;
            if (assignment == null) {
              return const Text('This assignment is no longer available.');
            }
            final rolls =
                rows(data['rolls'])
                    .where((row) => row['assignment_id'] == assignmentId)
                    .toList()
                  ..sort(
                    (a, b) => (a['roll_number'] as int).compareTo(
                      b['roll_number'] as int,
                    ),
                  );
            final entryTimes =
                rolls
                    .map((row) => DateTime.tryParse('${row['created_at']}'))
                    .nonNulls
                    .toList()
                  ..sort();
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 10,
              children: [
                for (final (label, value) in <(String, Object?)>[
                  ('Operator Name', assignment['operator_name']),
                  ('Machine / DIA', _machine(assignment)),
                  ('Job Number', assignment['job_number']),
                  ('Party Name', assignment['party']),
                  (
                    'Assignment Start Time',
                    _sessionTime(assignment['scheduled_start']),
                  ),
                  (
                    'Assignment End Time',
                    _sessionTime(assignment['scheduled_end']),
                  ),
                  (
                    'Last Roll Added Time',
                    entryTimes.isEmpty
                        ? 'Not recorded'
                        : _sessionTime(entryTimes.last.toIso8601String()),
                  ),
                ])
                  Text('$label: ${cellText(value)}'),
                if (!_active(assignment)) const Text('This session has ended.'),
                _table(
                  ['Roll No.', 'Weight (kg)', 'Entry Time'],
                  [
                    for (final roll in rolls)
                      [
                        Text('${roll['roll_number']}'),
                        Text(kg(grams(roll['weight_kg']))),
                        Text(_rollTime(roll)),
                      ],
                  ],
                ),
                Text('Total Rolls: ${rolls.length}'),
                Text('Total Roll Weight: ${kg(_weight(rolls))} kg'),
              ],
            );
          }, () => ref.invalidate(provider)),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

Future<String?> _correction(BuildContext context) => showDialog<String>(
  context: context,
  builder: (_) => const _CorrectionForm(),
);

class _CorrectionForm extends StatefulWidget {
  const _CorrectionForm();
  @override
  State<_CorrectionForm> createState() => _CorrectionFormState();
}

class _CorrectionFormState extends State<_CorrectionForm> {
  final controller = TextEditingController();
  final form = GlobalKey<FormState>();
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Request Correction'),
    content: Form(
      key: form,
      child: TextFormField(
        controller: controller,
        maxLength: 1000,
        maxLines: 3,
        decoration: const InputDecoration(labelText: 'Correction message'),
        validator: (value) => value?.trim().isEmpty != false
            ? 'Enter a correction message.'
            : null,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          if (form.currentState!.validate()) {
            Navigator.pop(context, controller.text.trim());
          }
        },
        child: const Text('Return Rolls'),
      ),
    ],
  );
}

class _OperatorAvatar extends StatelessWidget {
  const _OperatorAvatar({this.operator, this.photo});
  final RowData? operator;
  final Uint8List? photo;
  @override
  Widget build(BuildContext context) {
    final url = operator?['photo_url'] as String?;
    return CircleAvatar(
      radius: 27,
      backgroundImage: photo != null
          ? MemoryImage(photo!)
          : url != null && url.isNotEmpty
          ? NetworkImage(url)
          : null,
      child: photo == null && (url == null || url.isEmpty)
          ? const Icon(Icons.person_outline)
          : null,
    );
  }
}

class _OperatorForm extends StatefulWidget {
  const _OperatorForm({required this.operations, this.operator});
  final OperatorOperations operations;
  final RowData? operator;
  @override
  State<_OperatorForm> createState() => _OperatorFormState();
}

class _OperatorFormState extends State<_OperatorForm> {
  final form = GlobalKey<FormState>();
  late final name = TextEditingController(
    text: widget.operator?['full_name'] ?? widget.operator?['name'],
  );
  late final phone = TextEditingController(text: widget.operator?['phone']);
  late final details = TextEditingController(text: widget.operator?['details']);
  late bool enabled = widget.operator == null || _enabled(widget.operator!);
  Uint8List? photo;
  bool busy = false;
  String? error;
  @override
  void dispose() {
    name.dispose();
    phone.dispose();
    details.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (busy || !form.currentState!.validate()) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      RowData result = {};
      if (widget.operator case final operator?) {
        await widget.operations.saveOperator(
          operator: operator,
          name: name.text.trim(),
          phone: phone.text.trim(),
          details: details.text.trim(),
          enabled: enabled,
          photo: photo,
        );
      } else {
        result = await widget.operations.createOperator(
          name: name.text.trim(),
          phone: phone.text.trim(),
          details: details.text.trim(),
          photo: photo,
        );
      }
      if (mounted) Navigator.pop(context, result);
    } catch (failure) {
      if (mounted) setState(() => error = friendlyError(failure));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.operator == null ? 'Add Operator' : 'Edit Operator'),
    content: SizedBox(
      width: 440,
      child: SingleChildScrollView(
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 14,
            children: [
              Center(
                child: InkWell(
                  onTap: busy
                      ? null
                      : () async {
                          try {
                            final picked = widget.operator == null
                                ? await captureOperatorPhoto()
                                : await pickOperatorPhoto();
                            if (mounted && picked != null) {
                              setState(() => photo = picked);
                            }
                          } catch (failure) {
                            if (mounted) {
                              setState(() => error = friendlyError(failure));
                            }
                          }
                        },
                  borderRadius: BorderRadius.circular(30),
                  child: Tooltip(
                    message: widget.operator == null
                        ? 'Take profile photo (optional)'
                        : 'Choose profile photo (optional)',
                    child: _OperatorAvatar(
                      operator: widget.operator,
                      photo: photo,
                    ),
                  ),
                ),
              ),
              const Center(child: Text('Profile Photo (optional)')),
              if (widget.operator == null && photo != null)
                TextButton.icon(
                  onPressed: busy
                      ? null
                      : () async {
                          try {
                            final captured = await captureOperatorPhoto();
                            if (mounted && captured != null) {
                              setState(() => photo = captured);
                            }
                          } catch (failure) {
                            if (mounted) {
                              setState(() => error = friendlyError(failure));
                            }
                          }
                        },
                  icon: const Icon(Icons.camera_alt_outlined),
                  label: const Text('Retake Photo'),
                ),
              TextFormField(
                controller: name,
                enabled: !busy,
                maxLength: 120,
                decoration: const InputDecoration(labelText: 'Operator Name'),
                validator: (value) => value?.trim().isEmpty != false
                    ? 'Enter the operator name.'
                    : null,
              ),
              TextFormField(
                controller: phone,
                enabled: !busy,
                keyboardType: TextInputType.phone,
                maxLength: 20,
                decoration: const InputDecoration(labelText: 'Mobile Number'),
                validator: (value) =>
                    RegExp(
                          r'^\+?[0-9\s-]{10,20}$',
                        ).hasMatch(value?.trim() ?? '') &&
                        RegExp(r'\d').allMatches(value!).length >= 10 &&
                        RegExp(r'\d').allMatches(value).length <= 15
                    ? null
                    : 'Enter a mobile number with 10–15 digits.',
              ),
              TextFormField(
                controller: details,
                enabled: !busy,
                maxLength: 1000,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Additional Details',
                ),
              ),
              if (widget.operator != null) ...[
                Text('Mobile Login: ${widget.operator!['login']}'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Account access'),
                  subtitle: const Text(
                    'Historical assignments and rolls are preserved.',
                  ),
                  value: enabled,
                  onChanged: busy
                      ? null
                      : (value) => setState(() => enabled = value),
                ),
              ],
              if (error != null)
                Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: busy ? null : save,
        child: Text(
          busy
              ? 'Saving…'
              : widget.operator == null
              ? 'Create Operator'
              : 'Save Operator',
        ),
      ),
    ],
  );
}

class _OperatorSections extends StatelessWidget {
  const _OperatorSections({
    required this.selected,
    required this.pending,
    required this.onSelected,
  });
  final int selected;
  final int? pending;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final columns = bounds.maxWidth >= 880 ? 4 : 2;
      final colors = Theme.of(context).colorScheme;
      const sections = [
        ('Assignments', Icons.assignment_outlined),
        ('Operators', Icons.people_outline),
        ('Production Approvals', Icons.fact_check_outlined),
        ('Approval History', Icons.history),
      ];
      final labelStyle = Theme.of(
        context,
      ).textTheme.labelLarge!.copyWith(fontWeight: FontWeight.w700);
      final textScaler = MediaQuery.textScalerOf(context);
      final labelWidth = (bounds.maxWidth - (columns - 1) * 10) / columns - 16;
      var labelHeight = 0.0;
      for (final section in sections) {
        final painter = TextPainter(
          text: TextSpan(text: section.$1, style: labelStyle),
          textDirection: Directionality.of(context),
          textScaler: textScaler,
        )..layout(maxWidth: labelWidth);
        if (painter.height > labelHeight) labelHeight = painter.height;
        painter.dispose();
      }
      final contentHeight = 24 + 24 + 12 + labelHeight + textScaler.scale(18);
      final tileHeight = contentHeight < 116 ? 116.0 : contentHeight;
      return Column(
        spacing: 10,
        children: [
          for (var first = 0; first < sections.length; first += columns)
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var index = first; index < first + columns; index++) ...[
                    if (index > first) const SizedBox(width: 10),
                    Expanded(
                      child: Semantics(
                        selected: selected == index,
                        button: true,
                        child: Material(
                          color: selected == index
                              ? colors.primaryContainer
                              : colors.surface,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(
                              color: selected == index
                                  ? colors.primary
                                  : colors.outlineVariant,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            key: ValueKey('operator-section-$index'),
                            onTap: () => onSelected(index),
                            child: SizedBox(
                              height: tileHeight,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 12,
                                ),
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  spacing: 6,
                                  children: [
                                    Icon(
                                      sections[index].$2,
                                      color: selected == index
                                          ? colors.onPrimaryContainer
                                          : colors.primary,
                                    ),
                                    Text(
                                      sections[index].$1,
                                      textAlign: TextAlign.center,
                                      style: labelStyle.copyWith(
                                        color: selected == index
                                            ? colors.onPrimaryContainer
                                            : colors.onSurface,
                                      ),
                                    ),
                                    if (index == 2 && pending != null)
                                      Text(
                                        '$pending pending',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: selected == index
                                              ? colors.onPrimaryContainer
                                              : colors.onSurfaceVariant,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      );
    },
  );
}

Widget _assignmentDayIndicator(DateTime base, DateTime selected) => Builder(
  builder: (context) {
    final first = indiaTime(base), last = indiaTime(selected);
    final days = DateTime.utc(
      last.year,
      last.month,
      last.day,
    ).difference(DateTime.utc(first.year, first.month, first.day)).inDays;
    if (days <= 0) return const SizedBox.shrink();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primary.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        child: Text(
          days == 1 ? 'Next Day (+1 Day)' : '+$days Days',
          style: Theme.of(context).textTheme.labelSmall,
        ),
      ),
    );
  },
);

class _AssignmentTimePicker extends StatefulWidget {
  const _AssignmentTimePicker({required this.initial, this.after});
  final DateTime initial;
  final DateTime? after;
  @override
  State<_AssignmentTimePicker> createState() => _AssignmentTimePickerState();
}

class _AssignmentTimePickerState extends State<_AssignmentTimePicker> {
  late DateTime selected;
  late int hourIndex;
  late final FixedExtentScrollController hours;
  late final FixedExtentScrollController minutes;

  @override
  void initState() {
    super.initState();
    final local = indiaTime(widget.initial);
    selected = DateTime.utc(
      local.year,
      local.month,
      local.day,
      local.hour,
      local.minute,
    ).subtract(const Duration(hours: 5, minutes: 30));
    hourIndex = 24000 + local.hour;
    hours = FixedExtentScrollController(initialItem: hourIndex);
    minutes = FixedExtentScrollController(initialItem: local.minute);
  }

  @override
  void dispose() {
    hours.dispose();
    minutes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final valid =
        widget.after == null ||
        (selected.isAfter(widget.after!) && selected.isAfter(DateTime.now()));
    final textStyle = Theme.of(context).textTheme.titleLarge;
    final overlay = CupertinoPickerDefaultSelectionOverlay(
      background: Theme.of(context).colorScheme.primary.withValues(alpha: .08),
    );
    return AlertDialog(
      title: Text(widget.after == null ? 'Start Time (IST)' : 'End Time (IST)'),
      content: SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  DateFormat('hh:mm a').format(indiaTime(selected)),
                  style: textStyle,
                ),
                _assignmentDayIndicator(
                  widget.after ?? widget.initial,
                  selected,
                ),
              ],
            ),
            SizedBox(
              height: 190,
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: CupertinoPicker.builder(
                      key: const ValueKey('assignment-time-hours'),
                      scrollController: hours,
                      itemExtent: 44,
                      selectionOverlay: overlay,
                      onSelectedItemChanged: (index) => setState(() {
                        // Preserve the signed hour delta: 12 changes AM/PM, 24 advances
                        // one whole day. Modulo clock labels must not discard rotations.
                        selected = selected.add(
                          Duration(hours: index - hourIndex),
                        );
                        hourIndex = index;
                      }),
                      itemBuilder: (_, index) {
                        final hour = index % 24;
                        return Center(
                          child: Text(
                            '${(hour % 12 == 0 ? 12 : hour % 12).toString().padLeft(2, '0')} ${hour < 12 ? 'AM' : 'PM'}',
                            style: textStyle,
                          ),
                        );
                      },
                    ),
                  ),
                  Text(':', style: textStyle),
                  Expanded(
                    flex: 2,
                    child: CupertinoPicker(
                      key: const ValueKey('assignment-time-minutes'),
                      scrollController: minutes,
                      itemExtent: 44,
                      looping: true,
                      selectionOverlay: overlay,
                      onSelectedItemChanged: (minute) => setState(() {
                        selected = selected.add(
                          Duration(
                            minutes: minute - indiaTime(selected).minute,
                          ),
                        );
                      }),
                      children: [
                        for (var minute = 0; minute < 60; minute++)
                          Center(
                            child: Text(
                              minute.toString().padLeft(2, '0'),
                              style: textStyle,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Text(
              valid
                  ? 'Scroll hours forward past midnight for Next Day.'
                  : 'End time must be later than Start Time and must not have passed.',
              style: valid
                  ? Theme.of(context).textTheme.bodySmall
                  : TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('assignment-time-confirm'),
          onPressed: valid ? () => Navigator.pop(context, selected) : null,
          child: const Text('Set Time'),
        ),
      ],
    );
  }
}

class _AssignmentForm extends StatefulWidget {
  const _AssignmentForm({
    super.key,
    required this.data,
    required this.date,
    required this.shift,
    required this.operations,
    required this.onSaved,
    this.existing,
    this.inline = false,
  });
  final RowData data;
  final DateTime date;
  final Shift shift;
  final OperatorOperations operations;
  final VoidCallback onSaved;
  final RowData? existing;
  final bool inline;
  @override
  State<_AssignmentForm> createState() => _AssignmentFormState();
}

class _AssignmentFormState extends State<_AssignmentForm> {
  late String? operatorId = widget.existing?['operator_id'];
  late String? machineId = widget.existing?['machine_id']?.toString();
  late String? programId = widget.existing?['program_id'];
  late DateTime startsAt =
      DateTime.tryParse('${widget.existing?['scheduled_start']}') ??
      DateTime.now().toUtc();
  late DateTime? endsAt = DateTime.tryParse(
    '${widget.existing?['scheduled_end']}',
  );
  bool busy = false;
  String? error;

  Future<void> _chooseTime(bool start) async {
    var current = start
        ? startsAt
        : endsAt ?? startsAt.add(const Duration(hours: 1));
    if (!start && !current.isAfter(startsAt)) {
      current = current.add(
        Duration(days: startsAt.difference(current).inDays + 1),
      );
    }
    final picked = await showDialog<DateTime>(
      context: context,
      builder: (_) => _AssignmentTimePicker(
        initial: current,
        after: start ? null : startsAt,
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (start) {
        startsAt = picked;
        if (endsAt != null && !endsAt!.isAfter(startsAt)) {
          endsAt = endsAt!.add(
            Duration(days: startsAt.difference(endsAt!).inDays + 1),
          );
        }
      } else {
        endsAt = picked;
      }
      error = null;
    });
  }

  Future<void> save() async {
    if (busy ||
        operatorId == null ||
        machineId == null ||
        programId == null ||
        endsAt == null ||
        !endsAt!.isAfter(startsAt)) {
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.operations.assignOperator(
        operatorId: operatorId!,
        machineId: int.parse(machineId!),
        programId: programId!,
        date: widget.date,
        shift: widget.shift,
        assignmentId: widget.existing?['id'],
        startsAt: startsAt,
        endsAt: endsAt,
      );
      if (!mounted) return;
      widget.onSaved();
      if (!widget.inline) {
        Navigator.pop(context);
      } else {
        setState(() {
          machineId = null;
          programId = null;
        });
        notify(context, 'Machine and job assigned.');
      }
    } catch (failure) {
      if (mounted) setState(() => error = friendlyError(failure));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final machines = rows(widget.data['machines']).toList()
      ..sort(compareMachineDias);
    final machine = machines
        .where((row) => row['id'].toString() == machineId)
        .firstOrNull;
    final programs = rows(widget.data['programs'])
        .where(
          (row) =>
              row['completed'] != true &&
              row['archived_at'] == null &&
              row['dia']?.toString() == machineDiaValue(machine),
        )
        .toList();
    final selected = programs.where((row) => _id(row) == programId).firstOrNull;
    final endValid =
        endsAt != null &&
        endsAt!.isAfter(startsAt) &&
        endsAt!.isAfter(DateTime.now());
    final overlaps =
        endValid &&
        rows(widget.data['reservations'] ?? widget.data['assignments']).any((
          row,
        ) {
          if (row['id'] == widget.existing?['id'] ||
              row['machine_id']?.toString() != machineId ||
              row['ended_at'] != null) {
            return false;
          }
          final first = DateTime.tryParse('${row['scheduled_start']}');
          final last = DateTime.tryParse('${row['scheduled_end']}');
          return first != null &&
              last != null &&
              startsAt.isBefore(last) &&
              first.isBefore(endsAt!);
        });
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        SearchPicker(
          label: 'Select Operator',
          placeholder: 'Select Operator',
          value: operatorId,
          enabled: !busy,
          options: {
            for (final row in rows(widget.data['operators']).where(_enabled))
              _id(row): cellText(row['full_name'] ?? row['name']),
          },
          onChanged: (value) => setState(() => operatorId = value),
        ),
        SearchPicker(
          label: 'Select Machine / DIA',
          placeholder: 'Select Machine / DIA',
          value: machine == null ? null : machineId,
          enabled: !busy,
          options: {
            for (final row in machines)
              row['id'].toString(): '${machineDiaLabel(row)} · ${row['name']}',
          },
          onChanged: (value) => setState(() {
            machineId = value;
            programId = null;
          }),
        ),
        SearchPicker(
          label: 'Select Job Number',
          placeholder: 'Select Job Number',
          value: selected == null ? null : programId,
          enabled: !busy && machine != null,
          options: {
            for (final row in programs)
              _id(
                row,
              ): '${row['job_number']} · ${row['party']} · Program ${row['position']} · ${row['specification']}',
          },
          onChanged: (value) => setState(() => programId = value),
        ),
        if (machine != null && programs.isEmpty)
          const Text('No eligible job programs for this DIA.'),
        if (selected != null) _jobDetails(selected),
        OutlinedButton.icon(
          key: const ValueKey('assignment-start-time'),
          onPressed: busy ? null : () => _chooseTime(true),
          icon: const Icon(Icons.schedule),
          label: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text(
                'Start Time · ${DateFormat('h:mm a').format(indiaTime(startsAt))} IST',
              ),
              _assignmentDayIndicator(DateTime.now(), startsAt),
            ],
          ),
        ),
        OutlinedButton.icon(
          key: const ValueKey('assignment-end-time'),
          onPressed: busy ? null : () => _chooseTime(false),
          icon: const Icon(Icons.schedule),
          label: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text(
                endsAt == null
                    ? 'End Time · Required'
                    : 'End Time · ${DateFormat('h:mm a').format(indiaTime(endsAt!))} IST',
              ),
              if (endsAt != null) _assignmentDayIndicator(startsAt, endsAt!),
            ],
          ),
        ),
        if (endsAt != null && !endValid)
          const Text(
            'End time must be later than start time and must not have passed.',
          ),
        if (overlaps)
          const Text(
            'This machine is already reserved during the selected time interval.',
          ),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        FilledButton(
          onPressed:
              busy ||
                  operatorId == null ||
                  machine == null ||
                  selected == null ||
                  !endValid ||
                  overlaps
              ? null
              : save,
          child: Text(busy ? 'Saving…' : 'Assign Machine & Job'),
        ),
      ],
    );
    return widget.inline
        ? Panel(padding: const EdgeInsets.all(14), child: body)
        : AlertDialog(
            title: const Text('Correct Assignment'),
            content: SizedBox(
              width: 560,
              child: SingleChildScrollView(child: body),
            ),
            actions: [
              TextButton(
                onPressed: busy || widget.existing == null
                    ? null
                    : () async {
                        setState(() => busy = true);
                        try {
                          await widget.operations.endOperatorAssignment(
                            _id(widget.existing!),
                          );
                          if (!context.mounted) {
                            return;
                          }
                          widget.onSaved();
                          Navigator.pop(context);
                        } catch (failure) {
                          if (mounted) {
                            setState(() {
                              busy = false;
                              error = friendlyError(failure);
                            });
                          }
                        }
                      },
                child: const Text('End Session'),
              ),
              TextButton(
                onPressed: busy ? null : () => Navigator.pop(context),
                child: const Text('Close'),
              ),
            ],
          );
  }
}
