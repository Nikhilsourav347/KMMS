import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/domain.dart';
import '../../core/production_widgets.dart';
import '../../core/repository.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';

final _productionChoicesProvider = FutureProvider.autoDispose<List<RowData>>((
  ref,
) {
  ref.watch(revisionsProvider(Dataset.jobs).select((update) => update.value));
  return ref.watch(repositoryProvider).productionChoices();
});

class ProductionScreen extends StatelessWidget {
  const ProductionScreen({super.key});

  @override
  Widget build(BuildContext context) => const DefaultTabController(
    length: 2,
    child: Column(
      children: [
        TabBar(
          tabs: [
            Tab(text: 'Record production'),
            Tab(text: 'Entry history'),
          ],
        ),
        Expanded(
          child: TabBarView(
            physics: NeverScrollableScrollPhysics(),
            children: [_ProductionForm(), _ProductionHistory()],
          ),
        ),
      ],
    ),
  );
}

class _ProductionForm extends ConsumerStatefulWidget {
  const _ProductionForm();
  @override
  ConsumerState<_ProductionForm> createState() => _ProductionFormState();
}

class _ProductionFormState extends ConsumerState<_ProductionForm>
    with AutomaticKeepAliveClientMixin {
  DateTime? date;
  Shift? shift;
  String? dia;
  String? jobId;
  Future<RowData>? details;
  bool busy = false;
  bool remoteChanges = false;
  bool _confirmingFilters = false;
  int _refreshVersion = 0;
  Map<String, String> _retainedDraft = const {};
  @override
  bool get wantKeepAlive => true;

  void _read([Map<String, String> draft = const {}]) {
    _resetSheet(draft);
    final id = jobId;
    details = id == null || dia == null || date == null || shift == null
        ? null
        : ref.read(repositoryProvider).productionSheet(id, date!, shift!);
  }

  void _resetSheet(Map<String, String> draft) {
    _refreshVersion++;
    remoteChanges = false;
    _retainedDraft = draft;
    _sheetKey = GlobalKey<_SheetState>();
  }

  void _showSavedSheet(RowData result, [Map<String, String> draft = const {}]) {
    _resetSheet(draft);
    details = SynchronousFuture(result);
  }

  Future<void> _refreshSavedSheet() async {
    final id = jobId;
    if (id == null || date == null || shift == null) return;
    final version = ++_refreshVersion;
    try {
      final result = await ref
          .read(repositoryProvider)
          .productionSheet(id, date!, shift!);
      if (!mounted || version != _refreshVersion) return;
      if (busy || _sheetKey.currentState?.changed == true) {
        setState(() => remoteChanges = true);
      } else {
        setState(() => _showSavedSheet(result));
      }
    } catch (_) {
      if (mounted && version == _refreshVersion) {
        setState(() => remoteChanges = true);
      }
    }
  }

  Future<void> _complete(RowData job, RowData program) async {
    final operations = ref.read(operationsProvider);
    final saved = _savedProduction(program);
    if (operations == null ||
        busy ||
        _confirmingFilters ||
        !saved.eligible ||
        program['completed'] == true) {
      return;
    }
    final drafts = _sheetKey.currentState?.draftQuantities() ?? {};
    final discardDraft = drafts.remove(program['id']) != null;
    setState(() => busy = true);
    try {
      final reason = await requestProductionReason(
        context,
        title: 'Complete program?',
        details: [
          Text('Job ${job['job_number']} · ${job['party']}'),
          Text(
            'DIA ${program['dia']} · ${program['specification']} · Loop ${program['loop_length']}',
          ),
          QuantityCards([
            ('Ordered Quantity', '${kg(saved.ordered)} kg'),
            ('Actual Cumulative Production', '${kg(saved.actual)} kg'),
            (
              'Production Loss',
              '${kg(saved.shortage)} kg (${saved.percentageOf(saved.shortage)})',
            ),
            (
              'Excess Production',
              '${kg(saved.excess)} kg (${saved.percentageOf(saved.excess)})',
            ),
          ], blue: true),
          if (saved.aboveTolerance)
            const Text('Saved production is above the 110% tolerance.'),
          if (discardDraft)
            const Text(
              'Completion uses saved production and will discard this program’s unsaved quantity.',
            ),
        ],
        label: saved.shortage > 0
            ? 'Production loss reason'
            : saved.excess > 0
            ? 'Excess production reason'
            : 'Completion reason (optional)',
        reasonRequired: saved.actual != saved.ordered,
        action: 'Confirm Completion',
      );
      if (!mounted || reason == null) return;
      await operations.completeProgram(program, reason);
      if (mounted) {
        ref.invalidate(_productionChoicesProvider);
        setState(() => _read(drafts));
        notify(context, 'Program completed.');
      }
    } catch (error) {
      if (mounted) {
        setState(() => remoteChanges = true);
        notify(context, friendlyError(error));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save(RowData change) async {
    if (busy || _confirmingFilters) return;
    final drafts = _sheetKey.currentState?.draftQuantities() ?? {};
    drafts.remove(change['program_id']);
    setState(() => busy = true);
    try {
      final saved = await ref.read(repositoryProvider).saveProduction(
        jobId!,
        date!,
        shift!,
        [change],
      );
      if (mounted) {
        setState(() => _showSavedSheet(saved, drafts));
        notify(context, 'Production saved.');
      }
    } catch (e) {
      if (mounted) notify(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _changeFilters(VoidCallback change) async {
    if (busy || _confirmingFilters) return;
    final sheet = _sheetKey.currentState;
    if (sheet?.changed == true) {
      _confirmingFilters = true;
      try {
        final ok = await confirm(
          context,
          'Discard unsaved quantities?',
          'Changing the production selection will clear this draft.',
          action: 'Discard',
        );
        if (!mounted || !ok) return;
      } finally {
        _confirmingFilters = false;
      }
    }
    setState(() {
      change();
      _read();
    });
  }

  var _sheetKey = GlobalKey<_SheetState>();
  @override
  Widget build(BuildContext context) {
    super.build(context);
    final ribDias = ref.watch(ribDiasProvider);
    final canComplete = ref.watch(operationsProvider) != null;
    ref.listen(
      revisionsProvider(Dataset.production).select((update) => update.value),
      (_, revision) {
        if (revision == null || details == null) return;
        if (busy || _sheetKey.currentState?.changed == true) {
          if (!remoteChanges) setState(() => remoteChanges = true);
        } else {
          _refreshSavedSheet();
        }
      },
    );
    final choices = date != null && shift != null
        ? ref.watch(_productionChoicesProvider)
        : null;
    return PageBody(
      children: [
        const SectionTitle(
          'Production Entry',
          detail:
              'The night shift is recorded against the date it started in IST.',
        ),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  DateField(
                    'Production date',
                    date,
                    busy
                        ? null
                        : (value) {
                            if (date == value) return;
                            _changeFilters(() {
                              date = value;
                              dia = null;
                              jobId = null;
                            });
                          },
                    last: indiaToday(),
                  ),
                  SegmentedButton<Shift>(
                    emptySelectionAllowed: shift == null,
                    segments: const [
                      ButtonSegment(value: Shift.morning, label: Text('Day')),
                      ButtonSegment(value: Shift.night, label: Text('Night')),
                    ],
                    selected: shift == null ? {} : {shift!},
                    onSelectionChanged: date == null || busy
                        ? null
                        : (value) {
                            if (shift == value.firstOrNull) return;
                            _changeFilters(() {
                              shift = value.firstOrNull;
                              dia = null;
                              jobId = null;
                            });
                          },
                  ),
                ],
              ),
              if (choices != null) ...[
                const SizedBox(height: 12),
                loadView(
                  choices,
                  (jobs) => _pickers(jobs, ribDias),
                  () => ref.invalidate(_productionChoicesProvider),
                ),
              ],
            ],
          ),
        ),
        if (remoteChanges)
          Notice(
            'Job or production data changed while this draft was open.',
            action: TextButton(
              onPressed: busy ? null : () => _changeFilters(() {}),
              child: const Text('Reload'),
            ),
          ),
        if (details == null)
          const Notice(
            'Select the production date, shift, DIA and job to load its programs.',
            icon: Icons.inventory_2_outlined,
          )
        else
          FutureBuilder<RowData>(
            future: details,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Column(
                  children: [
                    LinearProgressIndicator(),
                    SizedBox(height: 8),
                    Text('Loading production sheet…'),
                  ],
                );
              }
              if (snapshot.hasError) {
                return Notice(
                  friendlyError(snapshot.error!),
                  action: TextButton(
                    onPressed: () => setState(_read),
                    child: const Text('Retry'),
                  ),
                );
              }
              final result = snapshot.data!;
              final job = related(result, 'job');
              if (job == null) {
                return const Notice(
                  'This job is unavailable. Select another job.',
                );
              }
              if (job['archived_at'] != null) {
                return const Notice(
                  'This job is archived. Select another job to record production.',
                );
              }
              return _Sheet(
                key: _sheetKey,
                job: job,
                programs: rows(
                  result['programs'],
                ).where((program) => cellText(program['dia']) == dia).toList(),
                dia: dia!,
                shift: shift!,
                busy: busy,
                initialDraft: _retainedDraft,
                onSave: save,
                onComplete: canComplete
                    ? (program) => _complete(job, program)
                    : null,
                refresh: () => _changeFilters(() {}),
              );
            },
          ),
      ],
    );
  }

  Widget _pickers(List<RowData> choices, Set<String> ribDias) {
    final jobsByDia = <String, Map<String, String>>{};
    for (final job in choices) {
      final party = related(job, 'party')?['name'];
      final label = '${job['job_number']} · ${cellText(party)}';
      for (final program in rows(job['programs'])) {
        final value = cellText(program['dia']);
        (jobsByDia[value] ??= {})[job['id'] as String] = label;
      }
    }
    if (jobsByDia.isEmpty) {
      return const Notice('No jobs have programs available for production.');
    }

    final options = jobsByDia[dia];
    return Column(
      spacing: 12,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InputDecorator(
          decoration: const InputDecoration(labelText: 'DIA'),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              hint: const Text('Select DIA'),
              value: options == null ? null : dia,
              isExpanded: true,
              items: [
                for (final value in sortedDias(
                  jobsByDia.keys,
                  ribDias: ribDias,
                ))
                  DropdownMenuItem(value: value, child: Text(value)),
              ],
              onChanged: busy
                  ? null
                  : (value) {
                      if (dia == value) return;
                      _changeFilters(() {
                        dia = value;
                        jobId = null;
                      });
                    },
            ),
          ),
        ),
        if (options != null)
          SearchPicker(
            label: 'Select job number',
            value: jobId,
            enabled: !busy,
            options: options,
            onChanged: (value) {
              if (jobId != value) _changeFilters(() => jobId = value);
            },
          )
        else if (dia != null)
          const Notice('This DIA no longer has jobs available for production.'),
      ],
    );
  }
}

ProgramProduction _savedProduction(RowData program) => ProgramProduction(
  grams(program['ordered_kg']),
  program['produced_kg'] == null
      ? grams(program['previous_kg']) + grams(program['shift_kg'])
      : grams(program['produced_kg']),
);

class _Sheet extends StatefulWidget {
  const _Sheet({
    super.key,
    required this.job,
    required this.programs,
    required this.dia,
    required this.shift,
    required this.busy,
    required this.initialDraft,
    required this.onSave,
    required this.onComplete,
    required this.refresh,
  });
  final RowData job;
  final List<RowData> programs;
  final String dia;
  final Shift shift;
  final bool busy;
  final Map<String, String> initialDraft;
  final ValueChanged<RowData> onSave;
  final ValueChanged<RowData>? onComplete;
  final VoidCallback refresh;

  @override
  State<_Sheet> createState() => _SheetState();
}

class _SheetState extends State<_Sheet> {
  final fields = <String, TextEditingController>{};
  final fieldKeys = <String, GlobalKey<FormFieldState<String>>>{};

  bool _changed(RowData program) {
    if (program['completed'] == true) return false;
    final original = program['manual_kg'] ?? program['shift_kg'];
    final entry = fields[program['id']]?.text.trim() ?? '';
    return original == null
        ? entry.isNotEmpty
        : parseGrams(entry) != grams(original);
  }

  bool get changed => widget.programs.any(_changed);

  Map<String, String> draftQuantities() => {
    for (final program in widget.programs)
      if (_changed(program))
        program['id'] as String: fields[program['id']]!.text,
  };

  @override
  void initState() {
    super.initState();
    for (final program in widget.programs) {
      if (program['completed'] == true) continue;
      final id = program['id'] as String;
      final shift = program['manual_kg'] ?? program['shift_kg'];
      fieldKeys[id] = GlobalKey<FormFieldState<String>>();
      fields[id] = TextEditingController(
        text:
            widget.initialDraft[id] ?? (shift == null ? '' : kg(grams(shift))),
      );
    }
  }

  @override
  void dispose() {
    for (final field in fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  void apply(RowData program) {
    final id = program['id'] as String;
    if (!fieldKeys[id]!.currentState!.validate()) return;
    if (!_changed(program)) {
      notify(context, 'Enter a new or corrected quantity.');
      return;
    }
    widget.onSave({
      'program_id': id,
      'quantity_kg': kg(parseGrams(fields[id]!.text)!),
      'version': program['shift_version'],
      'manual_component': true,
    });
  }

  @override
  Widget build(BuildContext context) {
    final job = widget.job;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 3,
                children: [
                  Text(
                    'Job ${job['job_number']} · ${job['party']}',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  if ((job['yarn'] as String? ?? '').isNotEmpty)
                    Text('Yarn · ${job['yarn']}'),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Reload job and production',
              onPressed: widget.busy ? null : widget.refresh,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        if (widget.programs.isEmpty)
          const Notice('This job has no programs for the selected DIA.')
        else ...[
          Text(
            'DIA ${widget.dia}',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          for (final program in widget.programs)
            _ProductionLine(
              program: program,
              field: fields[program['id']],
              fieldKey: fieldKeys[program['id']],
              shift: widget.shift,
              busy: widget.busy,
              save: () => apply(program),
              complete: widget.onComplete == null
                  ? null
                  : () => widget.onComplete!(program),
            ),
        ],
      ],
    );
  }
}

class _ProductionLine extends StatelessWidget {
  const _ProductionLine({
    required this.program,
    required this.field,
    required this.fieldKey,
    required this.shift,
    required this.busy,
    required this.save,
    required this.complete,
  });

  final RowData program;
  final TextEditingController? field;
  final GlobalKey<FormFieldState<String>>? fieldKey;
  final Shift shift;
  final bool busy;
  final VoidCallback save;
  final VoidCallback? complete;

  @override
  Widget build(BuildContext context) {
    final saved = _savedProduction(program);
    final completed = program['completed'] == true;
    final remarks = (program['remarks'] as String? ?? '').trim();
    return Panel(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Text(
            'Program ${program['position']} · ${program['specification']}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          if (program['loop_length'] != null || remarks.isNotEmpty)
            Text(
              [
                if (program['loop_length'] != null)
                  'Loop length ${program['loop_length']}',
                if (remarks.isNotEmpty) remarks,
              ].join(' · '),
            ),
          if (!completed)
            TextFormField(
              key: fieldKey,
              controller: field,
              enabled: !busy,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: grams(program['approved_operator_kg']) > 0
                    ? '${shift.label} Shift Manual Production (kg)'
                    : '${shift.label} Shift Production (kg)',
                helperText: grams(program['approved_operator_kg']) > 0
                    ? '${kg(grams(program['approved_operator_kg']))} kg from approved operator rolls is included separately.'
                    : program['shift_version'] == null
                    ? null
                    : 'Saved entry · edit to correct',
              ),
              validator: (value) {
                final number = parseGrams(value);
                return number == null || number < 0 || number >= 1000000000000
                    ? 'Enter a non-negative quantity with up to 3 decimal places.'
                    : null;
              },
            ),
          QuantityCards([
            ('Total Ordered Quantity', '${kg(saved.ordered)} kg'),
            ('Total Production', '${kg(saved.actual)} kg'),
          ]),
          _ProductionProgress(production: saved),
          if (completed)
            Align(
              alignment: Alignment.centerLeft,
              child: ProductionStatusBadge(
                completed: true,
                ready: false,
                shortage: grams(program['loss_kg']),
                excess: grams(program['excess_kg']),
              ),
            )
          else ...[
            if (saved.shortage > 0 || saved.excess > 0)
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (saved.shortage > 0)
                    ToneBadge(
                      'Shortage: ${kg(saved.shortage)} kg',
                      productionAmber,
                    ),
                  if (saved.excess > 0)
                    ToneBadge('Excess: ${kg(saved.excess)} kg', millBlue),
                  if (saved.aboveTolerance)
                    const ToneBadge('Above 110% tolerance', productionAmber),
                ],
              ),
            FilledButton(
              key: ValueKey('save-production-${program['id']}'),
              onPressed: busy ? null : save,
              child: const Text('Save Production'),
            ),
            if (complete != null)
              if (saved.eligible)
                FilledButton(
                  key: ValueKey('complete-${program['id']}'),
                  style: FilledButton.styleFrom(
                    backgroundColor: completionGreen,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: busy ? null : complete,
                  child: const Text('Complete Program'),
                )
              else
                Text(
                  '${kg(saved.additionalToComplete)} kg more saved production required to complete.',
                ),
          ],
        ],
      ),
    );
  }
}

class _ProductionProgress extends StatelessWidget {
  const _ProductionProgress({required this.production});
  final ProgramProduction production;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      label: 'Production progress',
      value: production.percentage,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 5,
        children: [
          Text(
            'Production progress · ${production.percentage}',
            style: theme.textTheme.labelLarge,
          ),
          LinearProgressIndicator(
            value: production.fraction.clamp(0.0, 1.0),
            minHeight: 8,
            borderRadius: BorderRadius.circular(4),
            color: production.aboveTolerance
                ? productionAmber
                : theme.colorScheme.primary,
          ),
        ],
      ),
    );
  }
}

enum _HistoryGroup {
  date('Date'),
  party('Party'),
  job('Job number');

  const _HistoryGroup(this.label);
  final String label;
}

final _entriesProvider = FutureProvider.autoDispose
    .family<RowData, (DateTime, DateTime, Shift?, String?)>((ref, filters) {
      ref.watch(
        revisionsProvider(Dataset.production).select((update) => update.value),
      );
      return ref
          .read(repositoryProvider)
          .report(
            start: filters.$1,
            end: filters.$2,
            shift: filters.$3,
            jobId: filters.$4,
          );
    });

class _ProductionHistory extends ConsumerStatefulWidget {
  const _ProductionHistory();
  @override
  ConsumerState<_ProductionHistory> createState() => _ProductionHistoryState();
}

class _ProductionHistoryState extends ConsumerState<_ProductionHistory> {
  DateTime end = indiaToday();
  late DateTime start = DateTime(end.year, end.month, end.day - 6);
  _HistoryGroup group = _HistoryGroup.date;
  Shift? shift;
  String? jobId;
  final pending = <String>{};

  Future<void> changeEntry(RowData entry, {required bool delete}) async {
    final id = entry['id'] as String;
    if (!pending.add(id)) return;
    setState(() {});
    final productionDate = DateTime.parse(entry['production_date'] as String);
    final entryShift = Shift.values.byName(entry['shift'] as String);
    final summary =
        'Job ${entry['job_number']} · DIA ${entry['dia']}\n'
        '${prettyDate(productionDate)} · ${entryShift.label} shift · ${kg(grams(entry['quantity_kg']))} kg';
    try {
      if (delete) {
        final agreed = await confirm(
          context,
          'Delete production entry?',
          summary,
          action: 'Delete entry',
        );
        if (!mounted || !agreed) return;
        await ref.read(operationsProvider)!.deleteProduction(entry);
      } else {
        final quantity = await showDialog<String>(
          context: context,
          builder: (_) => _EditEntryDialog(summary: summary, entry: entry),
        );
        if (!mounted || quantity == null) return;
        await ref.read(repositoryProvider).saveProduction(
          entry['job_id'] as String,
          productionDate,
          entryShift,
          [
            {
              'program_id': entry['program_id'],
              'version': entry['updated_at'],
              'quantity_kg': quantity,
            },
          ],
        );
      }
      if (mounted) {
        notify(
          context,
          delete ? 'Production entry deleted.' : 'Production entry updated.',
        );
      }
    } catch (error) {
      if (mounted) notify(context, friendlyError(error));
    } finally {
      if (mounted) setState(() => pending.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = _entriesProvider((start, end, shift, jobId));
    final result = ref.watch(provider);
    final jobs = ref.watch(jobsProvider);
    final ribDias = ref.watch(ribDiasProvider);
    final canEdit = ref.watch(operationsProvider) != null;
    return PageBody(
      children: [
        const SectionTitle('Production history'),
        Panel(
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DateField(
                'From',
                start,
                (value) => setState(() {
                  start = value;
                  if (end.isBefore(start)) end = start;
                }),
                last: indiaToday(),
              ),
              DateField(
                'To',
                end,
                (value) => setState(() => end = value),
                first: start,
                last: indiaToday(),
              ),
              DropdownButton<_HistoryGroup>(
                value: group,
                onChanged: (value) => setState(() => group = value!),
                items: [
                  for (final option in _HistoryGroup.values)
                    DropdownMenuItem(
                      value: option,
                      child: Text('Group by ${option.label}'),
                    ),
                ],
              ),
              DropdownButton<Shift?>(
                value: shift,
                onChanged: (value) => setState(() => shift = value),
                items: [
                  const DropdownMenuItem(
                    value: null,
                    child: Text('Both shifts'),
                  ),
                  for (final option in Shift.values)
                    DropdownMenuItem(
                      value: option,
                      child: Text('${option.label} shift'),
                    ),
                ],
              ),
              SizedBox(
                width: 290,
                child: loadView(
                  jobs,
                  (list) => SearchPicker(
                    label: 'Search by job number',
                    value: jobId,
                    options: {
                      for (final job in list)
                        job['id'] as String:
                            '${job['job_number']} · ${job['party']}',
                    },
                    onChanged: (value) => setState(() => jobId = value),
                  ),
                  () => ref.invalidate(jobsProvider),
                ),
              ),
            ],
          ),
        ),
        loadView(result, (payload) {
          final entries = rows(payload['entries']);
          if (entries.isEmpty) {
            return const Notice('No production entries in this period.');
          }
          final grouped = <String, List<RowData>>{};
          final field = switch (group) {
            _HistoryGroup.date => 'production_date',
            _HistoryGroup.party => 'party',
            _HistoryGroup.job => 'job_number',
          };
          for (final entry in entries) {
            final title = group == _HistoryGroup.date
                ? dbDateLabel(entry[field])
                : entry[field] as String;
            (grouped[title] ??= []).add(entry);
          }
          for (final group in grouped.values) {
            group.sort((a, b) {
              final dia = compareDias(
                a['dia']?.toString(),
                b['dia']?.toString(),
                ribDias: ribDias,
              );
              if (dia != 0) return dia;
              final day = cellText(
                a['production_date'],
              ).compareTo(cellText(b['production_date']));
              return day != 0
                  ? day
                  : cellText(a['id']).compareTo(cellText(b['id']));
            });
          }
          return Panel(
            padding: const EdgeInsets.all(10),
            child: Column(
              children: [
                for (final groupEntries in grouped.entries)
                  ExpansionTile(
                    title: Text(groupEntries.key),
                    subtitle: Text(
                      '${kg(groupEntries.value.fold(0, (total, row) => total + grams(row['quantity_kg'])))} kg',
                    ),
                    children: [
                      for (final e in groupEntries.value)
                        ListTile(
                          title: Text(
                            '${e['job_number']} · ${e['party']} · DIA ${e['dia']}',
                          ),
                          subtitle: Text(
                            '${dbDateLabel(e['production_date'])} · ${Shift.values.byName(e['shift']).label} · ${e['specification']}',
                          ),
                          trailing: Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text('${kg(grams(e['quantity_kg']))} kg'),
                              if (canEdit &&
                                  e['program_completed'] != true &&
                                  e['job_archived'] != true)
                                PopupMenuButton<bool>(
                                  tooltip: 'Production entry actions',
                                  enabled: !pending.contains(e['id']),
                                  onSelected: (delete) =>
                                      changeEntry(e, delete: delete),
                                  itemBuilder: (_) => const [
                                    PopupMenuItem(
                                      value: false,
                                      child: Text('Edit quantity'),
                                    ),
                                    PopupMenuItem(
                                      value: true,
                                      child: Text('Delete entry'),
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          );
        }, () => ref.invalidate(provider)),
      ],
    );
  }
}

class _EditEntryDialog extends StatefulWidget {
  const _EditEntryDialog({required this.summary, required this.entry});
  final String summary;
  final RowData entry;

  @override
  State<_EditEntryDialog> createState() => _EditEntryDialogState();
}

class _EditEntryDialogState extends State<_EditEntryDialog> {
  final form = GlobalKey<FormState>();
  late final quantity = TextEditingController(
    text: kg(grams(widget.entry['quantity_kg'])),
  );

  @override
  void dispose() {
    quantity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Edit production entry'),
    content: Form(
      key: form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          Text(widget.summary),
          TextFormField(
            controller: quantity,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Production quantity (kg)',
            ),
            validator: (value) {
              final grams = parseGrams(value);
              return grams == null || grams < 0
                  ? 'Enter a non-negative quantity with up to 3 decimals.'
                  : null;
            },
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
        onPressed: () {
          if (form.currentState!.validate()) {
            Navigator.pop(context, quantity.text.trim());
          }
        },
        child: const Text('Save quantity'),
      ),
    ],
  );
}
