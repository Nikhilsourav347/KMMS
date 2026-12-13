part of 'operators.dart';

int _effectiveApproval(RowData submission) =>
    submission['effective_approved_kg'] != null
    ? grams(submission['effective_approved_kg'])
    : submission['state'] == 'approved'
    ? grams(submission['weight_kg'])
    : 0;

List<Widget> _approvalFields(RowData submission) => [
  for (final field in <(String, Object?)>[
    ('Operator', submission['operator_name']),
    ('Machine / DIA', _machine(submission)),
    ('Job Number', submission['job_number']),
    ('Party Name', submission['party']),
    ('Production Date', dbDateLabel(_date(submission))),
    ('Shift', _shift(submission)),
    ('Assignment Start Time', _sessionTime(submission['scheduled_start'])),
    if (submission['ended_at'] != null)
      ('Actual End Time', _sessionTime(submission['ended_at'])),
    (
      'Total Rolls',
      submission['total_rolls'] ?? rows(submission['rolls']).length,
    ),
    ('Approved Production', '${kg(grams(submission['weight_kg']))} kg'),
    (
      'Approved By',
      submission['approved_by_name'] ?? submission['reviewed_by_name'] ?? 'You',
    ),
    (
      'Approval Date and Time',
      dbTimeLabel(submission['approved_at'] ?? submission['reviewed_at']),
    ),
  ])
    Text('${field.$1}: ${cellText(field.$2)}'),
  if (submission['state'] == 'cancelled')
    const Text('Approval cancelled · official contribution 0 kg'),
  if (submission['original_approved_kg'] != null &&
      grams(submission['original_approved_kg']) !=
          grams(submission['weight_kg']))
    Text(
      'Original Approved Production: ${kg(grams(submission['original_approved_kg']))} kg',
    ),
];

Future<void> _approvalDetails(
  BuildContext context,
  RowData submission, {
  String title = 'Approval Details',
}) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(title),
    content: SizedBox(
      width: 620,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          spacing: 10,
          children: [
            ..._approvalFields(submission),
            _table(
              ['Roll Number', 'Weight (kg)', 'Added Time'],
              [
                for (final roll in rows(submission['rolls']))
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
            ),
            if (rows(submission['reviews']).isNotEmpty) ...[
              Text(
                'Audit History',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              for (final review in rows(submission['reviews'])) ...[
                Text(
                  '${cellText(review['action'])} · ${cellText(review['actor_name'] ?? review['manager_name'])} · ${dbTimeLabel(review['recorded_at'])}',
                ),
                Text(
                  'Original quantity: ${kg(grams(review['previous_kg'] ?? review['old_quantity_kg']))} kg · Corrected quantity: ${kg(grams(review['corrected_kg'] ?? review['new_quantity_kg']))} kg',
                ),
                if (review['message']?.toString().isNotEmpty == true ||
                    review['reason']?.toString().isNotEmpty == true)
                  Text(cellText(review['reason'] ?? review['message'])),
                if (rows(
                  review['before_rolls'] ?? review['old_rolls'],
                ).isNotEmpty)
                  _table(
                    ['Original Roll', 'Weight (kg)', 'Added Time'],
                    [
                      for (final roll in rows(
                        review['before_rolls'] ?? review['old_rolls'],
                      ))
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
                  ),
                if (rows(
                  review['after_rolls'] ?? review['new_rolls'],
                ).isNotEmpty)
                  _table(
                    ['Corrected Roll', 'Weight (kg)', 'Added Time'],
                    [
                      for (final roll in rows(
                        review['after_rolls'] ?? review['new_rolls'],
                      ))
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
                  ),
              ],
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

Future<void> _workHistory(BuildContext context, RowData operator) =>
    Navigator.push<void>(
      context,
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(
            title: Text(
              '${operator['full_name'] ?? operator['name']} · Work History',
            ),
          ),
          body: SafeArea(
            child: PageBody(
              children: [
                _ApprovalHistory(operatorId: _id(operator), workHistory: true),
              ],
            ),
          ),
        ),
      ),
    );

class _ApprovalHistory extends ConsumerStatefulWidget {
  const _ApprovalHistory({this.operatorId, this.workHistory = false});
  final String? operatorId;
  final bool workHistory;
  @override
  ConsumerState<_ApprovalHistory> createState() => _ApprovalHistoryState();
}

class _ApprovalHistoryState extends ConsumerState<_ApprovalHistory> {
  DateTime? date;
  Shift? shift;
  String? operatorId, jobId;
  _Scope get scope => (date: date, shift: shift);
  @override
  void initState() {
    super.initState();
    operatorId = widget.operatorId;
  }

  @override
  Widget build(BuildContext context) => loadView(ref.watch(_workspace(scope)), (
    data,
  ) {
    final approved =
        rows(data['submissions'])
            .where(
              (row) => const ['approved', 'cancelled'].contains(row['state']),
            )
            .where(
              (row) =>
                  (operatorId == null || row['operator_id'] == operatorId) &&
                  (jobId == null || row['job_id'] == jobId),
            )
            .toList()
          ..sort(
            (a, b) => cellText(
              b['approved_at'] ?? b['reviewed_at'],
            ).compareTo(cellText(a['approved_at'] ?? a['reviewed_at'])),
          );
    final assignments = rows(data['assignments'])
        .where(
          (row) =>
              (operatorId == null || row['operator_id'] == operatorId) &&
              (jobId == null || row['job_id'] == jobId),
        )
        .toList();
    final jobs = <String, String>{
      for (final row in rows(data['assignments']))
        row['job_id'] as String: cellText(row['job_number']),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            FilterChip(
              label: const Text('All Dates'),
              selected: date == null,
              onSelected: (_) => setState(() => date = null),
            ),
            DateField(
              'Production Date',
              date,
              (value) => setState(() => date = value),
            ),
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'both', label: Text('Both Shifts')),
                ButtonSegment(value: 'morning', label: Text('Day')),
                ButtonSegment(value: 'night', label: Text('Night')),
              ],
              selected: {shift?.name ?? 'both'},
              onSelectionChanged: (value) => setState(
                () => shift = value.single == 'both'
                    ? null
                    : Shift.values.byName(value.single),
              ),
            ),
          ],
        ),
        if (widget.operatorId == null)
          SearchPicker(
            label: 'Operator',
            placeholder: 'All Operators',
            value: operatorId,
            options: {
              for (final row in rows(data['operators']))
                _id(row): cellText(row['full_name'] ?? row['name']),
            },
            onChanged: (value) => setState(() => operatorId = value),
          ),
        SearchPicker(
          label: 'Job Number',
          placeholder: 'All Jobs',
          value: jobId,
          options: jobs,
          onChanged: (value) => setState(() => jobId = value),
        ),
        Text(
          'Overall Approved Production: ${kg(approved.fold<int>(0, (sum, row) => sum + _effectiveApproval(row)))} kg',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (widget.workHistory)
          ..._workGroups(data, assignments)
        else if (approved.isEmpty)
          const Notice('No approval history matches these filters.')
        else
          Panel(
            padding: const EdgeInsets.all(4),
            child: _table(
              [
                'Date',
                'Shift',
                'Operator',
                'DIA',
                'Job Number',
                'Approved Quantity',
                'Action',
              ],
              [
                for (final submission in approved)
                  [
                    Text(dbDateLabel(_date(submission))),
                    Text(_shift(submission)),
                    Text(cellText(submission['operator_name'])),
                    Text('DIA ${submission['dia']}'),
                    Text(cellText(submission['job_number'])),
                    Text('${kg(_effectiveApproval(submission))} kg'),
                    PopupMenuButton<String>(
                      onSelected: (action) async {
                        if (action == 'view') {
                          await _approvalDetails(context, submission);
                          return;
                        }
                        final changed = await showDialog<bool>(
                          context: context,
                          builder: (_) => _ApprovalCorrection(
                            submission: submission,
                            cancel: action == 'cancel',
                            operations: ref.read(operatorOperationsProvider)!,
                          ),
                        );
                        if (changed == true && mounted) {
                          ref.invalidate(_workspace);
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: 'view',
                          child: Text('View Details'),
                        ),
                        if (submission['state'] == 'approved') ...[
                          const PopupMenuItem(
                            value: 'edit',
                            child: Text('Edit Approval'),
                          ),
                          const PopupMenuItem(
                            value: 'cancel',
                            child: Text('Cancel Approval'),
                          ),
                        ],
                      ],
                    ),
                  ],
              ],
            ),
          ),
      ],
    );
  }, () => ref.invalidate(_workspace(scope)));

  List<Widget> _workGroups(RowData data, List<RowData> assignments) {
    final byDate = <String, List<RowData>>{};
    for (final assignment in assignments) {
      (byDate[_date(assignment)] ??= []).add(assignment);
    }
    final dates = byDate.keys.toList()..sort((a, b) => b.compareTo(a));
    return [
      if (dates.isEmpty) const Notice('No work history matches these filters.'),
      for (final day in dates) ...[
        Text(dbDateLabel(day), style: Theme.of(context).textTheme.titleLarge),
        for (final value in Shift.values)
          if (byDate[day]!.any((row) => row['shift'] == value.name)) ...[
            Text(
              '${value.label} Shift',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            _table(
              [
                'Machine / DIA',
                'Job Number',
                'Party Name',
                'Total Rolls',
                'Approved Production',
                'Approval Date and Time',
                'Action',
              ],
              [
                for (final assignment in byDate[day]!.where(
                  (row) => row['shift'] == value.name,
                ))
                  [
                    Text(_machine(assignment)),
                    Text(cellText(assignment['job_number'])),
                    Text(cellText(assignment['party'])),
                    Text(
                      '${rows(data['rolls']).where((roll) => roll['assignment_id'] == _id(assignment)).length}',
                    ),
                    Text('${kg(grams(assignment['approved_kg']))} kg'),
                    Text(_lastApproval(data, assignment)),
                    TextButton(
                      onPressed: () => _workDetails(context, assignment, data),
                      child: const Text('View Details'),
                    ),
                  ],
              ],
            ),
            Text(
              '${value.label} Shift Total: ${kg(byDate[day]!.where((row) => row['shift'] == value.name).fold<int>(0, (sum, row) => sum + grams(row['approved_kg'])))} kg',
            ),
          ],
        Text(
          'Date Total: ${kg(byDate[day]!.fold<int>(0, (sum, row) => sum + grams(row['approved_kg'])))} kg',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ],
    ];
  }
}

String _lastApproval(RowData data, RowData assignment) {
  final approvals =
      rows(data['submissions'])
          .where(
            (row) =>
                row['assignment_id'] == _id(assignment) &&
                row['approved_at'] != null,
          )
          .toList()
        ..sort(
          (a, b) =>
              cellText(b['approved_at']).compareTo(cellText(a['approved_at'])),
        );
  return approvals.isEmpty ? '—' : dbTimeLabel(approvals.first['approved_at']);
}

Future<void> _workDetails(
  BuildContext context,
  RowData assignment,
  RowData data,
) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(_machine(assignment)),
    content: SizedBox(
      width: 600,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          spacing: 12,
          children: [
            _jobDetails(assignment),
            Text(
              '${dbDateLabel(_date(assignment))} · ${_shift(assignment)} Shift',
            ),
            _table(
              ['Roll Number', 'Weight (kg)', 'Added Time'],
              [
                for (final roll in rows(
                  data['rolls'],
                ).where((row) => row['assignment_id'] == _id(assignment)))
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
            ),
            Text(
              'Approved Production Quantity: ${kg(grams(assignment['approved_kg']))} kg',
            ),
            Text(
              'Submitted Production: ${kg(grams(assignment['submitted_kg']))} kg',
            ),
            Text(
              'Total Roll Weight: ${kg(_weight(rows(data['rolls']).where((r) => r['assignment_id'] == _id(assignment))))} kg',
            ),
            for (final submission in rows(data['submissions']).where(
              (row) =>
                  row['assignment_id'] == _id(assignment) &&
                  const ['approved', 'cancelled'].contains(row['state']),
            ))
              TextButton(
                onPressed: () => _approvalDetails(context, submission),
                child: Text(
                  'Approval · ${dbTimeLabel(submission['approved_at'] ?? submission['reviewed_at'])}',
                ),
              ),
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

class _ApprovalCorrection extends StatefulWidget {
  const _ApprovalCorrection({
    required this.submission,
    required this.cancel,
    required this.operations,
  });
  final RowData submission;
  final bool cancel;
  final OperatorOperations operations;
  @override
  State<_ApprovalCorrection> createState() => _ApprovalCorrectionState();
}

class _ApprovalCorrectionState extends State<_ApprovalCorrection> {
  final form = GlobalKey<FormState>();
  final reason = TextEditingController();
  late final rolls = rows(widget.submission['rolls']);
  late final weights = [
    for (final roll in rolls)
      TextEditingController(text: kg(grams(roll['weight_kg']))),
  ];
  bool busy = false;
  String? error;
  int get original => grams(widget.submission['weight_kg']);
  int get corrected => widget.cancel
      ? 0
      : weights.fold(0, (sum, field) => sum + (parseGrams(field.text) ?? 0));
  @override
  void dispose() {
    reason.dispose();
    for (final field in weights) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    if (busy || !form.currentState!.validate()) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (widget.cancel) {
        await widget.operations.cancelApproval(
          submission: widget.submission,
          reason: reason.text.trim(),
        );
      } else {
        await widget.operations.editApproval(
          submission: widget.submission,
          rolls: [
            for (final (index, roll) in rolls.indexed)
              {
                'id': roll['id'],
                'weight_kg': kg(parseGrams(weights[index].text)!),
              },
          ],
          reason: reason.text.trim(),
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (failure) {
      if (mounted) setState(() => error = friendlyError(failure));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.cancel ? 'Cancel Approval' : 'Edit Approval'),
    content: SizedBox(
      width: 600,
      child: SingleChildScrollView(
        child: Form(
          key: form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              ..._approvalFields(widget.submission),
              if (!widget.cancel)
                for (final (index, roll) in rolls.indexed)
                  TextFormField(
                    controller: weights[index],
                    enabled: !busy,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Roll ${roll['roll_number']} Weight (kg)',
                    ),
                    onChanged: (_) => setState(() {}),
                    validator: (value) {
                      final weight = parseGrams(value);
                      return weight == null ||
                              weight <= 0 ||
                              weight >= 1000000000000
                          ? 'Enter a positive weight with up to 3 decimal places.'
                          : null;
                    },
                  ),
              Text('Original Approved Production: ${kg(original)} kg'),
              Text('Corrected Production: ${kg(corrected)} kg'),
              Text(
                'Production Adjustment: ${corrected - original > 0 ? '+' : ''}${kg(corrected - original)} kg',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              if (widget.cancel)
                const Text(
                  'The approved quantity will be reversed and these rolls returned for correction and resubmission.',
                ),
              TextFormField(
                controller: reason,
                enabled: !busy,
                maxLength: 1000,
                maxLines: 3,
                decoration: InputDecoration(
                  labelText: widget.cancel
                      ? 'Cancellation reason'
                      : 'Correction reason',
                ),
                validator: (value) =>
                    value?.trim().isEmpty != false ? 'Enter a reason.' : null,
              ),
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
        child: const Text('Close'),
      ),
      FilledButton(
        onPressed: busy ? null : save,
        child: Text(
          busy
              ? 'Saving…'
              : widget.cancel
              ? 'Confirm Cancellation'
              : 'Save Correction',
        ),
      ),
    ],
  );
}
