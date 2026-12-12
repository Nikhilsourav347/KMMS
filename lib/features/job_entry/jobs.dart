import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/domain.dart';
import '../../core/production_widgets.dart';
import '../../core/repository.dart';
import '../../core/widgets.dart';

class JobsScreen extends ConsumerStatefulWidget {
  const JobsScreen({super.key, this.readOnly = false});
  final bool readOnly;
  @override
  ConsumerState<JobsScreen> createState() => _JobsScreenState();
}

enum _JobFilter { all, pending, completed, archived }

class _JobsScreenState extends ConsumerState<JobsScreen> {
  var filter = _JobFilter.all;
  String query = '';
  final removing = <String>{};

  Future<void> edit([RowData? job]) async {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _JobEditor(job: job),
    );
    if (saved == true && mounted) {
      notify(context, job == null ? 'Job created.' : 'Job updated.');
    }
  }

  Future<void> remove(RowData job, StaffOperations operations) async {
    final id = job['id'] as String;
    if (!removing.add(id)) return;
    setState(() {});
    try {
      final approved = await confirm(
        context,
        'Delete job ${job['job_number']}?',
        '${job['party']}. A job with production, bookings or other dependencies will be archived with its history.',
        action: 'Delete or archive',
      );
      if (!mounted || !approved) return;
      final archived = await operations.removeJob(job);
      if (mounted) {
        notify(
          context,
          archived ? 'Job archived. Its history was kept.' : 'Job deleted.',
        );
      }
    } catch (error) {
      if (mounted) notify(context, friendlyError(error));
    } finally {
      if (mounted) setState(() => removing.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(jobsProvider);
    final operations = ref.watch(operationsProvider);
    return PageBody(
      children: [
        SectionTitle(
          widget.readOnly ? 'Job Monitoring' : 'Job Entry',
          detail: widget.readOnly
              ? 'Review orders and production progress.'
              : 'Manage orders and their individual knitting programs.',
          action: widget.readOnly
              ? null
              : FilledButton.icon(
                  onPressed: edit,
                  icon: const Icon(Icons.add),
                  label: const Text('New job'),
                ),
        ),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                onChanged: (value) =>
                    setState(() => query = value.trim().toLowerCase()),
                decoration: const InputDecoration(
                  labelText: 'Search by job number or party',
                  prefixIcon: Icon(Icons.search),
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final (option, label) in [
                    (_JobFilter.all, 'All jobs'),
                    (_JobFilter.pending, 'Pending'),
                    (_JobFilter.completed, 'Completed'),
                    (_JobFilter.archived, 'Archived'),
                  ])
                    ChoiceChip(
                      label: Text(label),
                      selected: filter == option,
                      onSelected: (_) => setState(() => filter = option),
                    ),
                ],
              ),
            ],
          ),
        ),
        loadView(data, (jobs) {
          final visible = jobs.where(
            (job) =>
                (switch (filter) {
                  _JobFilter.all => job['archived_at'] == null,
                  _JobFilter.pending =>
                    job['archived_at'] == null && job['completed'] != true,
                  _JobFilter.completed =>
                    job['archived_at'] == null && job['completed'] == true,
                  _JobFilter.archived => job['archived_at'] != null,
                }) &&
                ('${job['job_number']}'.toLowerCase().contains(query) ||
                    '${job['party']}'.toLowerCase().contains(query)),
          );
          if (visible.isEmpty) {
            return const Notice(
              'No jobs match these filters.',
              icon: Icons.assignment_outlined,
            );
          }
          return Panel(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            child: Column(
              children: [
                for (final job in visible)
                  ListTile(
                    onTap: () => showJobDetails(
                      context,
                      job,
                      allowReopen: widget.readOnly,
                    ),
                    title: Text(
                      '${job['job_number']} · ${job['party']}',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(
                          '${dbDateLabel(job['job_date'])} · ${kg(grams(job['produced_kg']))} / ${kg(grams(job['ordered_kg']))} kg',
                        ),
                        if (job['archived_at'] == null ||
                            job['completed'] == true)
                          ProductionStatusBadge(
                            completed: job['completed'] == true,
                            ready: job['ready'] == true,
                            shortage: grams(job['loss_kg']),
                            excess: grams(job['excess_kg']),
                          ),
                      ],
                    ),
                    leading: const Icon(Icons.assignment_outlined),
                    trailing: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (!widget.readOnly && job['archived_at'] == null)
                          IconButton(
                            tooltip: 'Edit job ${job['job_number']}',
                            onPressed: removing.contains(job['id'])
                                ? null
                                : () => edit(job),
                            icon: const Icon(Icons.edit_outlined),
                          ),
                        if (!widget.readOnly &&
                            job['archived_at'] == null &&
                            operations != null)
                          IconButton(
                            tooltip: 'Delete job ${job['job_number']}',
                            onPressed: removing.contains(job['id'])
                                ? null
                                : () => remove(job, operations),
                            icon: const Icon(Icons.delete_outline),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        }, () => ref.invalidate(jobsProvider)),
      ],
    );
  }
}

Future<void> showJobDetails(
  BuildContext context,
  RowData job, {
  bool allowReopen = false,
}) => showDialog<void>(
  context: context,
  builder: (_) => _JobDetails(job: job, allowReopen: allowReopen),
);

class _JobDetails extends ConsumerStatefulWidget {
  const _JobDetails({required this.job, required this.allowReopen});
  final RowData job;
  final bool allowReopen;

  @override
  ConsumerState<_JobDetails> createState() => _JobDetailsState();
}

class _JobDetailsState extends ConsumerState<_JobDetails> {
  final _reopening = <Object?>{};

  Future<void> _reopen(RowData program, StaffOperations operations) async {
    final id = program['id'];
    if (!_reopening.add(id)) return;
    setState(() {});
    try {
      final reason = await requestProductionReason(
        context,
        title: 'Reopen program?',
        details: [
          Text(
            'Job ${widget.job['job_number']} · DIA ${program['dia']} · ${program['specification']}',
          ),
          const Text(
            'Reopening allows production corrections and records the reason in the completion history.',
          ),
        ],
        label: 'Correction reason',
        reasonRequired: true,
        action: 'Confirm Reopening',
      );
      if (!mounted || reason == null) return;
      await operations.reopenProgram(program, reason);
      if (mounted) {
        ref.invalidate(programsProvider(widget.job['id'] as String));
        ref.invalidate(jobsProvider);
        notify(context, 'Program reopened for correction.');
      }
    } catch (error) {
      if (mounted) notify(context, friendlyError(error));
    } finally {
      if (mounted) setState(() => _reopening.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final job = widget.job;
    final id = job['id'] as String;
    final deleted = job['deleted'] == true;
    final liveJobs = deleted ? null : ref.watch(jobsProvider).value;
    final current = liveJobs?.where((row) => row['id'] == id).firstOrNull;
    final gone = deleted || (liveJobs != null && current == null);
    final summary = {...job, ...?current};
    final operations =
        widget.allowReopen && !gone && summary['archived_at'] == null
        ? ref.watch(operationsProvider)
        : null;
    final provider = programsProvider(id);
    final details = gone
        ? AsyncData(rows(job['programs']))
        : ref.watch(provider);
    final ribDias = ref.watch(ribDiasProvider);
    final status = gone
        ? 'Deleted'
        : summary['archived_at'] != null
        ? 'Archived'
        : productionStatus(
            completed: summary['completed'] == true,
            ready: summary['ready'] == true,
          );
    final total = ProgramProduction(
      grams(summary['ordered_kg']),
      grams(summary['produced_kg']),
    );
    return AlertDialog(
      title: Text('Job ${summary['job_number']}'),
      content: SizedBox(
        width: 555,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${summary['party']} · ${dbDateLabel(summary['job_date'])}'),
              Text('Yarn · ${summary['yarn']}'),
              if (gone || summary['archived_at'] != null)
                Text('Status · $status'),
              if (!gone &&
                  (summary['archived_at'] == null ||
                      summary['completed'] == true))
                ProductionStatusBadge(
                  completed: summary['completed'] == true,
                  ready: summary['ready'] == true,
                  shortage: grams(summary['loss_kg']),
                  excess: grams(summary['excess_kg']),
                  ordered: total.ordered,
                ),
              const SizedBox(height: 12),
              loadView(details, (programs) {
                final ordered = [
                  ...(programs.isEmpty ? rows(job['programs']) : programs),
                ]..sort((a, b) => compareProgramDias(a, b, ribDias: ribDias));
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 12,
                  children: [
                    QuantityCards([
                      ('Ordered Quantity', '${kg(total.ordered)} kg'),
                      ('Actual Production', '${kg(total.actual)} kg'),
                      (
                        'Pending Quantity',
                        '${kg(summary['pending_kg'] == null
                            ? summary['completed'] == true
                                  ? 0
                                  : total.shortage
                            : grams(summary['pending_kg']))} kg',
                      ),
                      ('Production Percentage', total.percentage),
                    ]),
                    for (final p in ordered)
                      _ProgramDetails(
                        program: p,
                        reopen:
                            p['completion_version'] != null &&
                                operations != null &&
                                !_reopening.contains(p['id'])
                            ? () => _reopen(p, operations)
                            : null,
                      ),
                  ],
                );
              }, () => ref.invalidate(provider)),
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
    );
  }
}

class _ProgramDetails extends StatelessWidget {
  const _ProgramDetails({required this.program, this.reopen});
  final RowData program;
  final VoidCallback? reopen;

  @override
  Widget build(BuildContext context) {
    final quantities = ProgramProduction(
      grams(program['ordered_kg']),
      grams(program['produced_kg']),
    );
    final completed = program['completed'] == true;
    return Panel(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Text(
            'Program ${program['position']} · DIA ${program['dia']}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          Text('${program['specification']} · Loop ${program['loop_length']}'),
          if ((program['remarks'] as String? ?? '').isNotEmpty)
            Text('Remarks · ${program['remarks']}'),
          ProductionStatusBadge(
            completed: completed,
            ready: quantities.eligible,
            shortage: grams(program['loss_kg']),
            excess: grams(program['excess_kg']),
            ordered: quantities.ordered,
          ),
          QuantityCards([
            ('Ordered Quantity', '${kg(quantities.ordered)} kg'),
            ('Actual Production', '${kg(quantities.actual)} kg'),
            (
              'Pending Quantity',
              '${kg(completed ? 0 : quantities.shortage)} kg',
            ),
            ('Production Percentage', quantities.percentage),
          ]),
          if (completed) ...[
            if (program['legacy_completion'] == true)
              const Text('Legacy completion · date and reason unavailable')
            else ...[
              Text(
                'Completion Reason · ${cellText(program['completion_reason'])}',
              ),
              Text('Completed By · ${cellText(program['completed_by'])}'),
              Text('Completed At · ${dbTimeLabel(program['completed_at'])}'),
            ],
            if (reopen != null)
              OutlinedButton(
                onPressed: reopen,
                child: const Text('Reopen Program'),
              ),
          ],
        ],
      ),
    );
  }
}

class _ProgramDraft {
  _ProgramDraft([RowData? row])
    : id = row?['id'],
      originalDia = row?['dia']?.toString(),
      dia = row?['dia']?.toString(),
      loop = TextEditingController(text: row?['loop_length']?.toString()),
      order = TextEditingController(text: row?['ordered_kg']?.toString()),
      spec = TextEditingController(text: row?['specification']),
      remarks = TextEditingController(text: row?['remarks']),
      hasHistory = row?['has_history'] == true,
      finalized = row?['completed'] == true;

  static const custom = 'Others';
  late String? design = spec.text.isEmpty
      ? null
      : designs.contains(spec.text)
      ? spec.text
      : custom;

  final String? id;
  final String? originalDia;
  String? dia;
  final bool hasHistory;
  final bool finalized;
  final TextEditingController loop, order, spec, remarks;

  bool get empty =>
      id == null &&
      dia == null &&
      design == null &&
      [loop, order, spec, remarks].every((field) => field.text.trim().isEmpty);
  bool get complete =>
      dia != null &&
      (parseGrams(loop.text) ?? 0) > 0 &&
      (parseGrams(order.text) ?? 0) > 0 &&
      spec.text.trim().isNotEmpty &&
      (hasHistory || spec.text.trim().toLowerCase() != custom.toLowerCase());

  RowData get data => {
    'id': id,
    'dia': dia,
    'loop_length': loop.text.trim(),
    'ordered_kg': order.text.trim(),
    'specification': spec.text.trim(),
    'remarks': remarks.text.trim(),
  };

  void dispose() {
    for (final field in [loop, order, spec, remarks]) {
      field.dispose();
    }
  }
}

class _JobEditor extends ConsumerStatefulWidget {
  const _JobEditor({this.job});
  final RowData? job;

  @override
  ConsumerState<_JobEditor> createState() => _JobEditorState();
}

class _JobEditorState extends ConsumerState<_JobEditor> {
  final form = GlobalKey<FormState>();
  late final number = TextEditingController(text: widget.job?['job_number']);
  late final party = TextEditingController(text: widget.job?['party']);
  late final yarn = TextEditingController(text: widget.job?['yarn']);
  late DateTime date = widget.job == null
      ? indiaToday()
      : DateTime.parse(widget.job!['job_date']);
  final programs = <_ProgramDraft>[];
  // Disposed with the editor after the removed cards unmount.
  final removed = <_ProgramDraft>[];
  List<String> parties = [];
  bool loading = true;
  bool busy = false;
  String? error;
  String? loadError;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final repository = ref.read(repositoryProvider);
      final data = await Future.wait([
        repository.names('parties'),
        if (widget.job != null) repository.programs(widget.job!['id']),
      ]);
      if (!mounted) return;
      setState(() {
        parties = data[0].map((p) => p['name'] as String).toList();
        loadError = null;
        loading = false;
        if (widget.job == null) {
          programs.addAll(List.generate(5, (_) => _ProgramDraft()));
        } else {
          programs.addAll(data[1].map(_ProgramDraft.new));
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          loadError = friendlyError(e);
        });
      }
    }
  }

  @override
  void dispose() {
    number.dispose();
    party.dispose();
    yarn.dispose();
    for (final p in [...programs, ...removed]) {
      p.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    final lines = programs.where((p) => !p.empty).toList();
    if (!form.currentState!.validate() || party.text.trim().isEmpty) {
      setState(
        () => error = 'Enter the job number, party name and yarn details.',
      );
      return;
    }
    final active = ref.read(activeDiasProvider).value ?? const <String>[];
    if (lines.any((p) => p.dia != p.originalDia && !active.contains(p.dia))) {
      setState(() => error = 'Choose a DIA assigned to an active machine.');
      return;
    }
    if (lines.isEmpty || lines.any((p) => !p.complete)) {
      setState(
        () => error =
            'Add at least one complete program. Enter a DIA, positive loop length, ordered quantity and design. Use up to three decimal places.',
      );
      return;
    }
    final total = lines.fold(0, (n, p) => n + grams(p.order.text));
    final confirmed = await confirm(
      context,
      widget.job == null ? 'Create this job?' : 'Save job changes?',
      '${lines.length} program(s) · ${kg(total)} kg ordered.',
      action: 'Save',
    );
    if (!mounted || !confirmed) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await ref
          .read(repositoryProvider)
          .saveJob(
            existing: widget.job,
            date: date,
            number: number.text,
            party: party.text,
            yarn: yarn.text,
            programs: lines.map((p) => p.data).toList(),
          );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => error = friendlyError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final catalog = ref.watch(activeDiasProvider);
    final active = catalog.value ?? const <String>[];
    final ribDias = ref.watch(ribDiasProvider);
    final orderedPrograms = programs.indexed.toList()
      ..sort((a, b) {
        final dia = compareDias(a.$2.dia, b.$2.dia, ribDias: ribDias);
        return dia != 0 ? dia : a.$1.compareTo(b.$1);
      });
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text(
          widget.job == null
              ? 'New job'
              : 'Edit job ${widget.job!['job_number']}',
        ),
        content: SizedBox(
          width: 690,
          child: loading
              ? const Center(
                  heightFactor: 3,
                  child: CircularProgressIndicator(),
                )
              : loadError != null
              ? Notice(
                  loadError!,
                  action: OutlinedButton(
                    onPressed: () {
                      setState(() => loading = true);
                      _load();
                    },
                    child: const Text('Retry'),
                  ),
                )
              : SingleChildScrollView(
                  child: Form(
                    key: form,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: DateField(
                            'Job date',
                            date,
                            busy
                                ? null
                                : (value) => setState(() => date = value),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: number,
                          enabled: !busy,
                          maxLength: 60,
                          decoration: const InputDecoration(
                            labelText: 'Job number',
                            counterText: '',
                          ),
                          validator: (t) => (t ?? '').trim().isEmpty
                              ? 'Job number is required.'
                              : null,
                        ),
                        const SizedBox(height: 12),
                        SearchableNameField(
                          label: 'Party name',
                          controller: party,
                          names: parties,
                          enabled: !busy,
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          controller: yarn,
                          enabled: !busy,
                          maxLength: 240,
                          decoration: const InputDecoration(
                            labelText: 'Yarn details',
                            counterText: '',
                          ),
                          validator: (t) => (t ?? '').trim().isEmpty
                              ? 'Yarn details are required.'
                              : null,
                        ),
                        const SizedBox(height: 18),
                        Text(
                          'Program details',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        if (catalog.isLoading && !catalog.hasValue)
                          const LinearProgressIndicator()
                        else if (catalog.hasError)
                          Notice(
                            friendlyError(catalog.error!),
                            action: TextButton(
                              onPressed: () =>
                                  ref.invalidate(registeredMachinesProvider),
                              child: const Text('Retry'),
                            ),
                          )
                        else if (active.isEmpty)
                          const Notice(
                            'No active machines with a DIA are registered.',
                          ),
                        for (final (index, program) in orderedPrograms)
                          Padding(
                            key: ObjectKey(program),
                            padding: const EdgeInsets.only(bottom: 12),
                            child: _program(index, program, active),
                          ),
                        Wrap(
                          spacing: 12,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            OutlinedButton.icon(
                              onPressed: busy
                                  ? null
                                  : () => setState(
                                      () => programs.add(_ProgramDraft()),
                                    ),
                              icon: const Icon(Icons.add),
                              label: const Text('Add program'),
                            ),
                            _OrderedQuantity(programs: programs),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
        ),
        actions: [
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: busy || loading || loadError != null ? null : save,
            child: Text(busy ? 'Saving…' : 'Save job'),
          ),
        ],
      ),
    );
  }

  Widget _program(int index, _ProgramDraft p, List<String> active) {
    final theme = Theme.of(context);
    final hasOutput = p.hasHistory || p.finalized;
    final dia = p.dia;
    final original = p.originalDia;
    final choices = {
      for (final value in active) value: value,
      if (original != null && !active.contains(original))
        original: '$original (historical)',
    };
    return Panel(
      padding: const EdgeInsets.all(13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Program ${index + 1}',
                  style: theme.textTheme.titleMedium,
                ),
              ),
              IconButton(
                tooltip: 'Remove program ${index + 1}',
                onPressed: busy || hasOutput
                    ? null
                    : () => setState(() {
                        programs.remove(p);
                        removed.add(p);
                      }),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          LayoutBuilder(
            builder: (context, bounds) {
              final columns = bounds.maxWidth >= 530
                  ? 3
                  : bounds.maxWidth >= 305
                  ? 2
                  : 1;
              final width = (bounds.maxWidth - (columns - 1) * 9) / columns;
              return Wrap(
                spacing: 9,
                runSpacing: 9,
                children: [
                  SizedBox(
                    width: width,
                    child: SearchPicker(
                      label: 'Select DIA',
                      value: dia,
                      options: choices,
                      placeholder: dia == null ? null : '$dia (unavailable)',
                      enabled: !busy && !hasOutput && choices.isNotEmpty,
                      allowClear: false,
                      onChanged: (value) => setState(() => p.dia = value),
                    ),
                  ),
                  SizedBox(
                    width: width,
                    child: TextField(
                      controller: p.loop,
                      enabled: !busy && !hasOutput,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Loop length',
                      ),
                    ),
                  ),
                  SizedBox(
                    width: width,
                    child: TextField(
                      controller: p.order,
                      enabled: !busy && !p.finalized,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Quantity (kg)',
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: p.order,
            builder: (context, value, _) {
              final ordered = parseGrams(value.text) ?? 0;
              if (ordered <= 0) return const SizedBox.shrink();
              final tolerance = ProgramProduction(ordered, 0);
              return Padding(
                padding: const EdgeInsets.only(top: 12),
                child: QuantityCards([
                  ('Minimum Completion (90%)', '${tolerance.minimumKg} kg'),
                  ('Maximum Tolerance (110%)', '${tolerance.maximumKg} kg'),
                ], blue: true),
              );
            },
          ),
          const SizedBox(height: 9),
          DropdownButtonFormField<String>(
            isExpanded: true,
            initialValue: p.design,
            decoration: const InputDecoration(labelText: 'Design'),
            items: [
              for (final design in [...designs, _ProgramDraft.custom])
                DropdownMenuItem(
                  value: design,
                  child: Text(design, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: busy || hasOutput
                ? null
                : (value) => setState(() {
                    if (p.design != value) {
                      p.design = value;
                      p.spec.text = value == _ProgramDraft.custom
                          ? ''
                          : value ?? '';
                    }
                  }),
          ),
          if (p.design == _ProgramDraft.custom) ...[
            const SizedBox(height: 9),
            TextFormField(
              controller: p.spec,
              enabled: !busy && !hasOutput,
              maxLength: 120,
              decoration: const InputDecoration(labelText: 'Enter Design Name'),
              validator: (value) {
                final name = value?.trim() ?? '';
                return !hasOutput &&
                        (name.isEmpty || name.toLowerCase() == 'others')
                    ? 'Enter the custom design name.'
                    : null;
              },
            ),
          ],
          const SizedBox(height: 9),
          TextField(
            controller: p.remarks,
            enabled: !busy,
            maxLength: 360,
            maxLines: 2,
            decoration: const InputDecoration(
              labelText: 'Program remarks',
              counterText: '',
            ),
          ),
        ],
      ),
    );
  }
}

class _OrderedQuantity extends StatelessWidget {
  const _OrderedQuantity({required this.programs});
  final List<_ProgramDraft> programs;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge(programs.map((p) => p.order)),
    builder: (context, _) {
      final sum = programs.fold(
        0,
        (total, program) => total + grams(program.order.text),
      );
      return Text(
        'Total ordered · ${kg(sum)} kg',
        style: Theme.of(context).textTheme.titleSmall,
      );
    },
  );
}
