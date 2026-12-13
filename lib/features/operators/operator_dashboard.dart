part of 'operators.dart';

class OperatorDashboard extends ConsumerStatefulWidget {
  const OperatorDashboard({
    super.key,
    required this.staff,
    required this.logout,
    required this.theme,
    required this.onTheme,
  });

  final Staff staff;
  final Future<void> Function() logout;
  final ThemeMode theme;
  final ValueChanged<ThemeMode> onTheme;

  @override
  ConsumerState<OperatorDashboard> createState() => _OperatorDashboardState();
}

class _OperatorDashboardState extends ConsumerState<OperatorDashboard> {
  Future<void> _profileAction(String action) async {
    if (action == 'logout') {
      await widget.logout();
      return;
    }
    if (action == 'password') {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => OperatorPasswordChangeScreen(
            auth: ref.read(repositoryProvider).auth,
            onChanged: () => Navigator.pop(context),
          ),
        ),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => const _OperatorDetailsForm(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final profile = rows(
      ref.watch(_workspace((date: null, shift: null))).value?['operators'],
    ).firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          children: [
            Logo(size: 36),
            SizedBox(width: 8),
            Flexible(child: Text(companyName, overflow: TextOverflow.ellipsis)),
          ],
        ),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Profile',
            icon: const Icon(Icons.person_outline),
            onSelected: _profileAction,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'details', child: Text('Edit Details')),
              PopupMenuItem(value: 'password', child: Text('Change Password')),
              PopupMenuItem(value: 'logout', child: Text('Logout')),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: PageBody(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: millBlue,
                borderRadius: BorderRadius.circular(25),
              ),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Text(
                      'Machine Operations',
                      style: theme.textTheme.headlineMedium?.copyWith(
                        color: softCream,
                      ),
                    ),
                    Text(
                      widget.staff.name,
                      style: const TextStyle(color: Colors.white, fontSize: 16),
                    ),
                    if (profile?['phone'] != null)
                      Text(
                        '${profile!['phone']}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Card(
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: const ValueKey('operator-production-entry'),
                onTap: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const OperatorProductionEntryScreen(),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Row(
                    children: [
                      Icon(
                        Icons.inventory_2_outlined,
                        color: theme.colorScheme.primary,
                        size: 28,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          'Production Entry',
                          style: theme.textTheme.titleLarge,
                        ),
                      ),
                      Icon(
                        Icons.arrow_outward,
                        color: theme.colorScheme.primary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class OperatorProductionEntryScreen extends ConsumerStatefulWidget {
  const OperatorProductionEntryScreen({super.key});

  @override
  ConsumerState<OperatorProductionEntryScreen> createState() =>
      _OperatorProductionEntryState();
}

class _OperatorProductionEntryState
    extends ConsumerState<OperatorProductionEntryScreen> {
  late DateTime date = ShiftWindow.at(DateTime.now()).date;
  Shift shift = ShiftWindow.at(DateTime.now()).shift;
  String? assignmentId;

  @override
  Widget build(BuildContext context) {
    final scope = (date: date, shift: shift);
    return Scaffold(
      appBar: AppBar(title: const Text('Production Entry')),
      body: SafeArea(
        child: PageBody(
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                DateField(
                  'Production Date',
                  date,
                  (value) => setState(() {
                    date = value;
                    assignmentId = null;
                  }),
                ),
                SegmentedButton<Shift>(
                  segments: [
                    for (final value in Shift.values)
                      ButtonSegment(value: value, label: Text(value.label)),
                  ],
                  selected: {shift},
                  onSelectionChanged: (value) => setState(() {
                    shift = value.single;
                    assignmentId = null;
                  }),
                ),
              ],
            ),
            loadView(
              ref.watch(_workspace(scope)),
              (data) {
                final assignments =
                    rows(data['assignments']).where(_active).toList()
                      ..sort((left, right) {
                        final diameter = compareDias(
                          left['dia']?.toString(),
                          right['dia']?.toString(),
                          aIsRib: isRibMachine({
                            ...left,
                            'type': left['machine_type'],
                          }),
                          bIsRib: isRibMachine({
                            ...right,
                            'type': right['machine_type'],
                          }),
                        );
                        if (diameter != 0) return diameter;
                        return cellText(
                          left['machine_name'],
                        ).compareTo(cellText(right['machine_name']));
                      });
                final selected = assignments
                    .where((row) => _id(row) == assignmentId)
                    .firstOrNull;
                final dark = Theme.of(context).brightness == Brightness.dark;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 14,
                  children: [
                    Panel(
                      padding: EdgeInsets.zero,
                      child: ExpansionTile(
                        key: ValueKey((date, shift)),
                        title: const Text('Assigned Machines'),
                        subtitle: selected == null
                            ? null
                            : Text('DIA ${selected['dia']}'),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          12,
                          0,
                          12,
                          12,
                        ),
                        children: [
                          if (assignments.isEmpty)
                            const Padding(
                              padding: EdgeInsets.all(12),
                              child: Text('No active machine assignments.'),
                            ),
                          for (final assignment in assignments)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: SizedBox(
                                width: double.infinity,
                                child: TextButton(
                                  key: ValueKey(
                                    'operator-machine-${_id(assignment)}',
                                  ),
                                  onPressed: () => setState(
                                    () => assignmentId = _id(assignment),
                                  ),
                                  style: TextButton.styleFrom(
                                    backgroundColor:
                                        _id(assignment) == assignmentId
                                        ? const Color(0xFF264F85)
                                        : dark
                                        ? const Color(0xFF1B3454)
                                        : const Color(0xFFEAF1FC),
                                    foregroundColor:
                                        _id(assignment) == assignmentId
                                        ? Colors.white
                                        : dark
                                        ? const Color(0xFFA9CBFF)
                                        : millBlue,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                      vertical: 14,
                                    ),
                                    alignment: Alignment.centerLeft,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                  ),
                                  child: Text(
                                    [
                                      'DIA ${assignment['dia']}',
                                      if (assignments.any(
                                        (other) =>
                                            other['dia'] == assignment['dia'] &&
                                            other['machine_id'] !=
                                                assignment['machine_id'],
                                      ))
                                        cellText(assignment['machine_name']),
                                    ].join(' · '),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (selected != null)
                      _OperatorRollProduction(
                        key: ValueKey(_id(selected)),
                        assignment: selected,
                        data: data,
                      ),
                  ],
                );
              },
              () => ref.invalidate(_workspace(scope)),
            ),
          ],
        ),
      ),
    );
  }
}

// Retain the existing direct assignment entry for restored routes and callers.
class OperatorAssignmentScreen extends ConsumerWidget {
  const OperatorAssignmentScreen({super.key, required this.assignment});
  final RowData assignment;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = (
      date: DateTime.parse(_date(assignment)),
      shift: Shift.values.byName(assignment['shift'] as String),
    );
    return Scaffold(
      appBar: AppBar(title: Text('DIA ${assignment['dia']}')),
      body: SafeArea(
        child: PageBody(
          children: [
            loadView(
              ref.watch(_workspace(scope)),
              (data) {
                final selected = rows(
                  data['assignments'],
                ).where((row) => _id(row) == _id(assignment)).firstOrNull;
                if (selected == null) {
                  return const Notice(
                    'This assignment is no longer available.',
                  );
                }
                return _OperatorRollProduction(
                  assignment: selected,
                  data: data,
                );
              },
              () => ref.invalidate(_workspace(scope)),
            ),
          ],
        ),
      ),
    );
  }
}

class _OperatorRollProduction extends ConsumerStatefulWidget {
  const _OperatorRollProduction({
    super.key,
    required this.assignment,
    required this.data,
  });
  final RowData assignment;
  final RowData data;

  @override
  ConsumerState<_OperatorRollProduction> createState() =>
      _OperatorRollProductionState();
}

class _OperatorRollProductionState
    extends ConsumerState<_OperatorRollProduction> {
  bool busy = false;

  Future<void> _edit(List<RowData> rolls, [RowData? roll]) async {
    final number =
        roll?['roll_number'] as int? ??
        rolls.fold<int>(
              0,
              (value, row) => value > (row['roll_number'] as int)
                  ? value
                  : row['roll_number'] as int,
            ) +
            1;
    final weight = await showDialog<int>(
      context: context,
      builder: (_) => _RollForm(number: number, roll: roll),
    );
    if (weight == null || !mounted || busy) return;
    setState(() => busy = true);
    try {
      await ref
          .read(operatorOperationsProvider)!
          .saveRoll(
            assignmentId: _id(widget.assignment),
            existing: roll,
            weightGrams: weight,
          );
      if (mounted) ref.invalidate(_workspace);
    } catch (error) {
      if (mounted) notify(context, friendlyError(error));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _submit() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await ref
          .read(operatorOperationsProvider)!
          .submitRolls(_id(widget.assignment));
      if (mounted) {
        ref.invalidate(_workspace);
        notify(context, 'Rolls submitted to your manager.');
      }
    } catch (error) {
      if (mounted) notify(context, friendlyError(error));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final assignment = widget.assignment;
    final rolls =
        rows(
            widget.data['rolls'],
          ).where((row) => row['assignment_id'] == _id(assignment)).toList()
          ..sort(
            (left, right) => (left['roll_number'] as int).compareTo(
              right['roll_number'] as int,
            ),
          );
    final active = _active(assignment) && assignment['completed'] != true;
    final corrections = rows(widget.data['submissions'])
        .where(
          (row) =>
              row['assignment_id'] == _id(assignment) &&
              const [
                'returned',
                'correction',
                'cancelled',
              ].contains(row['state']) &&
              row['message']?.toString().isNotEmpty == true,
        )
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 14,
      children: [
        _jobDetails(assignment),
        const SectionTitle('Roll Production'),
        Text(
          'Total Roll Weight: ${kg(_weight(rolls))} kg',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        if (corrections.isNotEmpty)
          Text('Correction: ${corrections.last['message']}'),
        FilledButton.icon(
          onPressed: busy || !active ? null : () => _edit(rolls),
          icon: const Icon(Icons.add),
          label: const Text('Add Roll'),
        ),
        if (rolls.isEmpty)
          const Text('No rolls entered yet.')
        else
          Table(
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            columnWidths: const {
              0: FlexColumnWidth(.8),
              1: FlexColumnWidth(1.4),
              2: FlexColumnWidth(1.4),
              3: FlexColumnWidth(1),
            },
            border: TableBorder(
              horizontalInside: BorderSide(
                color: Theme.of(context).dividerColor,
              ),
            ),
            children: [
              TableRow(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                ),
                children: [
                  for (final label in [
                    'Roll No.',
                    'Weight (kg)',
                    'Time',
                    'Edit',
                  ])
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 12,
                      ),
                      child: Text(
                        label,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                ],
              ),
              for (final roll in rolls)
                TableRow(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        '${roll['roll_number']}',
                        textAlign: TextAlign.center,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        kg(grams(roll['weight_kg'])),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 8,
                      ),
                      child: Text(
                        _rollTime(roll),
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                    _editable(roll)
                        ? TextButton(
                            onPressed: busy || !active
                                ? null
                                : () => _edit(rolls, roll),
                            child: const Text('Edit'),
                          )
                        : const SizedBox(height: 44),
                  ],
                ),
            ],
          ),
        Text('Total Rolls: ${rolls.length}'),
        Text(
          'Total Roll Weight: ${kg(_weight(rolls))} kg',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        FilledButton(
          onPressed: busy || !active || !rolls.any(_editable) ? null : _submit,
          child: const Text(
            'Submit for Manager Approval',
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}

class _OperatorDetailsForm extends ConsumerStatefulWidget {
  const _OperatorDetailsForm();
  @override
  ConsumerState<_OperatorDetailsForm> createState() =>
      _OperatorDetailsFormState();
}

class _OperatorDetailsFormState extends ConsumerState<_OperatorDetailsForm> {
  final form = GlobalKey<FormState>();
  final name = TextEditingController();
  final details = TextEditingController();
  late final Future<RowData> profile;
  Uint8List? photo;
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    profile = ref.read(repositoryProvider).auth.profile().then((row) {
      if (mounted) {
        name.text = cellText(row['full_name']);
        details.text = row['details'] as String? ?? '';
      }
      return row;
    });
  }

  @override
  void dispose() {
    name.dispose();
    details.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (busy || form.currentState?.validate() != true) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await ref
          .read(operatorOperationsProvider)!
          .saveOwnOperator(
            name: name.text.trim(),
            details: details.text.trim(),
            photo: photo,
          );
      if (mounted) {
        ref.invalidate(_workspace);
        Navigator.pop(context);
        notify(context, 'Details saved.');
      }
    } catch (failure) {
      if (mounted) setState(() => error = friendlyError(failure));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Edit Details'),
    content: SizedBox(
      width: 440,
      child: FutureBuilder<RowData>(
        future: profile,
        builder: (context, snapshot) {
          if (snapshot.hasError) return Text(friendlyError(snapshot.error!));
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          return SingleChildScrollView(
            child: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 14,
                children: [
                  Center(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(30),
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
                                  setState(
                                    () => error = friendlyError(failure),
                                  );
                                }
                              }
                            },
                      child: Tooltip(
                        message: 'Choose profile photo',
                        child: _OperatorAvatar(
                          operator: snapshot.data,
                          photo: photo,
                        ),
                      ),
                    ),
                  ),
                  TextFormField(
                    controller: name,
                    enabled: !busy,
                    maxLength: 120,
                    decoration: const InputDecoration(
                      labelText: 'Display name',
                    ),
                    validator: (value) => value?.trim().isEmpty != false
                        ? 'Enter your name.'
                        : null,
                  ),
                  TextFormField(
                    controller: details,
                    enabled: !busy,
                    maxLength: 1000,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      labelText: 'Additional details',
                    ),
                  ),
                  if (error != null)
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: busy ? null : save,
        child: Text(busy ? 'Saving…' : 'Save Details'),
      ),
    ],
  );
}

class OperatorPasswordChangeScreen extends StatefulWidget {
  const OperatorPasswordChangeScreen({
    super.key,
    required this.auth,
    required this.onChanged,
    this.mandatory = false,
  });
  final MillAuth auth;
  final VoidCallback onChanged;
  final bool mandatory;

  @override
  State<OperatorPasswordChangeScreen> createState() =>
      _OperatorPasswordChangeState();
}

class _OperatorPasswordChangeState extends State<OperatorPasswordChangeScreen> {
  final form = GlobalKey<FormState>();
  final current = TextEditingController();
  final password = TextEditingController();
  final confirm = TextEditingController();
  bool busy = false;
  String? error;

  @override
  void dispose() {
    current.dispose();
    password.dispose();
    confirm.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (busy || !form.currentState!.validate()) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.auth.changePassword(current.text, password.text);
      if (mounted) widget.onChanged();
    } catch (failure) {
      if (mounted) setState(() => error = friendlyError(failure));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !widget.mandatory,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('Change Password'),
        automaticallyImplyLeading: !widget.mandatory,
      ),
      body: SafeArea(
        child: PageBody(
          children: [
            if (widget.mandatory) const Text('Set a new password to continue.'),
            Form(
              key: form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 14,
                children: [
                  TextFormField(
                    controller: current,
                    enabled: !busy,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Current password',
                    ),
                    autofillHints: const [AutofillHints.password],
                    validator: (value) => value?.isEmpty != false
                        ? 'Enter your current password.'
                        : null,
                  ),
                  TextFormField(
                    controller: password,
                    enabled: !busy,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'New password',
                    ),
                    autofillHints: const [AutofillHints.newPassword],
                    validator: (value) {
                      final text = value ?? '';
                      if (text.length < 12 || utf8.encode(text).length > 72) {
                        return 'Use 12–72 characters for your new password.';
                      }
                      if (text == current.text) {
                        return 'Choose a different password.';
                      }
                      return null;
                    },
                  ),
                  TextFormField(
                    controller: confirm,
                    enabled: !busy,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Confirm password',
                    ),
                    autofillHints: const [AutofillHints.newPassword],
                    validator: (value) => value != password.text
                        ? 'Passwords do not match.'
                        : null,
                  ),
                  if (error != null)
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  FilledButton(
                    onPressed: busy ? null : save,
                    child: Text(busy ? 'Saving…' : 'Change Password'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _RollForm extends StatefulWidget {
  const _RollForm({required this.number, this.roll});
  final int number;
  final RowData? roll;
  @override
  State<_RollForm> createState() => _RollFormState();
}

class _RollFormState extends State<_RollForm> {
  final form = GlobalKey<FormState>();
  late final weight = TextEditingController(
    text: widget.roll == null ? '' : kg(grams(widget.roll!['weight_kg'])),
  );
  @override
  void dispose() {
    weight.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Roll Number: ${widget.number}'),
    content: SizedBox(
      width: 340,
      child: Form(
        key: form,
        child: TextFormField(
          autofocus: true,
          controller: weight,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Roll Weight (kg)'),
          validator: (value) {
            final parsed = parseGrams(value);
            return parsed == null || parsed <= 0 || parsed >= 1000000000000
                ? 'Enter a positive weight with up to 3 decimal places.'
                : null;
          },
        ),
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
            Navigator.pop(context, parseGrams(weight.text));
          }
        },
        child: const Text('Save Roll'),
      ),
    ],
  );
}
