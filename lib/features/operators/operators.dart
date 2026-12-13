import 'dart:typed_data';
import 'dart:convert' show utf8;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
  return operations.operatorWorkspace(date: scope.date, shift: scope.shift);
});

String _id(RowData row) => row['id'] as String;
String _date(RowData row) => (row['date'] ?? row['production_date']) as String;
bool _enabled(RowData row) =>
    row['enabled'] != false && row['disabled_at'] == null;
bool _editable(RowData roll) =>
    roll['editable'] == true ||
    const ['open', 'draft', 'returned', 'correction'].contains(roll['state']);
bool _awaiting(RowData submission) =>
    const ['submitted', 'pending'].contains(submission['state']);
String _machine(RowData row) =>
    'DIA ${row['dia']} · ${row['machine_name'] ?? row['name']}';
String _shift(RowData row) => Shift.values.byName(row['shift'] as String).label;
int _weight(Iterable<RowData> rolls) =>
    rolls.fold(0, (sum, roll) => sum + grams(roll['weight_kg']));

Widget _table(List<String> columns, List<List<Widget>> records) =>
    SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        headingRowHeight: 44,
        dataRowMinHeight: 48,
        dataRowMaxHeight: 76,
        columnSpacing: 22,
        columns: [for (final label in columns) DataColumn(label: Text(label))],
        rows: [
          for (final record in records)
            DataRow(cells: [for (final cell in record) DataCell(cell)]),
        ],
      ),
    );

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
  DateTime date = indiaToday();
  Shift shift = ShiftWindow.at(DateTime.now()).shift;
  int section = 0;
  bool busy = false;
  bool get manager => widget.role == StaffRole.manager;
  _Scope get scope => (date: date, shift: shift);

  Future<void> _run(Future<void> Function(OperatorOperations) action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action(ref.read(operatorOperationsProvider)!);
      if (mounted) ref.invalidate(_workspace);
    } catch (error) {
      if (mounted) notify(context, friendlyError(error));
    } finally {
      if (mounted) setState(() => busy = false);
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
    final state = ref.watch(_workspace(scope));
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
                : rows(state.value!['submissions']).where(_awaiting).length,
            onSelected: (value) => setState(() => section = value),
          ),
        if (section != 3)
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
          }, () => ref.invalidate(_workspace(scope))),
      ],
    );
  }

  Widget _assignments(RowData data) {
    final assignments = rows(data['assignments']);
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
          'Current Assignments',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        if (assignments.isEmpty)
          const Notice('No assignments for this date and shift.')
        else
          Panel(
            padding: const EdgeInsets.all(4),
            child: _table(
              manager
                  ? [
                      'Machine / DIA',
                      'Operator Name',
                      'Job Number',
                      'Party Name',
                    ]
                  : [
                      'Operator Name',
                      'Machine / DIA',
                      'Job Number',
                      'Party Name',
                      'Approved Production',
                    ],
              [
                for (final assignment in assignments)
                  [
                    if (!manager)
                      TextButton(
                        onPressed: () =>
                            _inspect(data, assignment['operator_id'] as String),
                        child: Text(cellText(assignment['operator_name'])),
                      ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_machine(assignment)),
                        if (assignment['ended_at'] != null)
                          const Padding(
                            padding: EdgeInsets.only(left: 6),
                            child: Text('(Ended)'),
                          ),
                        if (manager && assignment['ended_at'] == null)
                          PopupMenuButton<String>(
                            enabled: !busy,
                            onSelected: (value) async {
                              if (value == 'edit') {
                                await _assignment(data, assignment);
                                return;
                              }
                              if (await confirm(
                                context,
                                'End assignment?',
                                'Rolls and production history will be preserved.',
                                action: 'End Assignment',
                              )) {
                                await _run(
                                  (api) => api.endOperatorAssignment(
                                    _id(assignment),
                                  ),
                                );
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                value: 'edit',
                                child: Text('Correct Assignment'),
                              ),
                              PopupMenuItem(
                                value: 'end',
                                child: Text('End Assignment'),
                              ),
                            ],
                          ),
                      ],
                    ),
                    if (manager) Text(cellText(assignment['operator_name'])),
                    Text(cellText(assignment['job_number'])),
                    Text(cellText(assignment['party'])),
                    if (!manager)
                      Text('${kg(grams(assignment['approved_kg']))} kg'),
                  ],
              ],
            ),
          ),
        if (!manager) _operators(data),
      ],
    );
  }

  Future<void> _inspect(RowData data, String operatorId) async {
    final operator = rows(
      data['operators'],
    ).where((row) => _id(row) == operatorId).firstOrNull;
    if (operator == null) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(cellText(operator['full_name'] ?? operator['name'])),
        content: SizedBox(
          width: 680,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 12,
              children: [
                _OperatorAvatar(operator: operator),
                Text('Mobile Number: ${operator['phone']}'),
                if (operator['details']?.toString().isNotEmpty == true)
                  Text('Additional Details: ${operator['details']}'),
                for (final assignment in rows(
                  data['assignments'],
                ).where((row) => row['operator_id'] == operatorId)) ...[
                  Text(
                    '${_machine(assignment)} · ${_shift(assignment)} Shift',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  _jobDetails(assignment),
                  _table(
                    ['Roll Number', 'Weight (kg)'],
                    [
                      for (final roll in rows(
                        data['rolls'],
                      ).where((row) => row['assignment_id'] == _id(assignment)))
                        [
                          Text('${roll['roll_number']}'),
                          Text(kg(grams(roll['weight_kg']))),
                        ],
                    ],
                  ),
                  Text(
                    'Approved Production Quantity: ${kg(grams(assignment['approved_kg']))} kg',
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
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
    final submissions = rows(data['submissions']).where(_awaiting).toList();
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
              final produced = grams(assignment['produced_kg']);
              final ordered = grams(assignment['ordered_kg']);
              return Panel(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    Text(
                      cellText(assignment['operator_name']),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    Text(
                      '${dbDateLabel(_date(assignment))} · ${_shift(assignment)} Shift · ${_machine(assignment)}',
                    ),
                    Text(
                      'Job ${assignment['job_number']} · ${assignment['party']} · ${assignment['specification']}',
                    ),
                    _table(
                      ['Roll Number', 'Weight (kg)'],
                      [
                        for (final roll in rolls)
                          [
                            Text('${roll['roll_number']}'),
                            Text(kg(grams(roll['weight_kg']))),
                          ],
                      ],
                    ),
                    for (final field in <(String, int)>[
                      ('Total Submitted Roll Weight', weight),
                      ('Ordered Quantity', ordered),
                      ('Previously Recorded Production', produced),
                      ('Production After Approval', produced + weight),
                      (
                        'Remaining Balance After Approval',
                        ordered > produced + weight
                            ? ordered - produced - weight
                            : 0,
                      ),
                    ])
                      Text('${field.$1}: ${kg(field.$2)} kg'),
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
                              await api.reviewRolls(
                                submissionId: _id(submission),
                                approve: true,
                              );
                              if (context.mounted) {
                                RowData? receipt;
                                try {
                                  final refreshed = await api.operatorWorkspace(
                                    date: date,
                                    shift: shift,
                                  );
                                  receipt = rows(refreshed['submissions'])
                                      .where(
                                        (row) => _id(row) == _id(submission),
                                      )
                                      .firstOrNull;
                                } catch (_) {
                                  if (context.mounted) {
                                    notify(
                                      context,
                                      'Production approved. Open Approval History to view the confirmation.',
                                    );
                                  }
                                }
                                if (context.mounted && receipt != null) {
                                  await _approvalDetails(
                                    context,
                                    receipt,
                                    title: 'Production Approved Successfully',
                                  );
                                }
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
                            final picked = await pickOperatorPhoto();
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
                    message: 'Choose profile photo (optional)',
                    child: _OperatorAvatar(
                      operator: widget.operator,
                      photo: photo,
                    ),
                  ),
                ),
              ),
              const Center(child: Text('Profile Photo (optional)')),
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
  bool busy = false;
  String? error;
  Future<void> save() async {
    if (busy || operatorId == null || machineId == null || programId == null) {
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
    final assigned = {
      for (final row in rows(widget.data['assignments']))
        if (row['ended_at'] == null && row['id'] != widget.existing?['id'])
          row['machine_id'],
    };
    final machines =
        rows(
            widget.data['machines'],
          ).where((row) => !assigned.contains(row['id'])).toList()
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
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        FilledButton(
          onPressed:
              busy || operatorId == null || machine == null || selected == null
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
                onPressed: busy ? null : () => Navigator.pop(context),
                child: const Text('Close'),
              ),
            ],
          );
  }
}
