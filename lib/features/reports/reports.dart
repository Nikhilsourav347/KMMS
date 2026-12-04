import 'dart:math';

import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/domain.dart';
import '../../core/repository.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'pdf_report.dart';
import 'report_model.dart';

final _reportProvider = FutureProvider.autoDispose
    .family<ReportData, ReportRequest>((ref, filters) async {
      ref.watch(
        revisionsProvider(Dataset.production).select((update) => update.value),
      );
      final repository = ref.watch(repositoryProvider);
      final machines = filters.byDia
          ? ref
                .watch(registeredMachinesProvider.future)
                .onError((_, _) => const <RowData>[])
          : Future.value(const <RowData>[]);
      final result = await repository.rangeReport(
        filters.start,
        filters.end,
        jobIds: filters.jobs.keys,
        dias: filters.dias,
      );

      final generated = DateTime.now().toUtc();
      final suffix = Random.secure()
          .nextInt(0x1000000)
          .toRadixString(16)
          .padLeft(6, '0')
          .toUpperCase();
      return ReportData(
        filters,
        result,
        generated: generated,
        reference: 'UKM-${generated.millisecondsSinceEpoch}-$suffix',
        machines: await machines,
      );
    });

typedef _OptionFilters = ({
  DateTime? start,
  DateTime? end,
  String jobs,
  String dias,
  Shift? shift,
  bool includeDates,
});

// NUL cannot occur in a PostgreSQL text value. A scalar key lets Riverpod
// share the same options request across unrelated widget rebuilds.
const _separator = '\u0000';

Map<String, String> _jobOptions(RowData? data) => {
  for (final row in rows(data?['jobs']))
    row['id'] as String: cellText(row['job_number']),
};

List<String> _diaOptions(RowData? data) =>
    sortedDias((data?['dias'] as List? ?? const []).cast<String>());

final _optionsProvider = FutureProvider.autoDispose
    .family<RowData, _OptionFilters>((ref, filters) {
      ref.watch(
        revisionsProvider(Dataset.production).select((update) => update.value),
      );
      if (filters.start == null &&
          filters.end == null &&
          filters.jobs.isEmpty) {
        ref.watch(
          revisionsProvider(Dataset.machines).select((update) => update.value),
        );
      }
      return ref
          .watch(repositoryProvider)
          .reportOptions(
            start: filters.start,
            end: filters.end,
            jobIds: filters.jobs.isEmpty
                ? const []
                : filters.jobs.split(_separator),
            dias: filters.dias.isEmpty
                ? const []
                : filters.dias.split(_separator),
            shift: filters.shift,
            includeDates: filters.includeDates,
          );
    });

enum _RangeMode {
  job('Job Number-wise'),
  dia('DIA-wise');

  const _RangeMode(this.label);
  final String label;
}

enum _JobDates {
  all('All Dates'),
  day('Specific Date');

  const _JobDates(this.label);
  final String label;
}

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  ReportKind kind = ReportKind.job;
  _RangeMode rangeMode = _RangeMode.job;
  _JobDates jobDates = _JobDates.all;
  DateTime? start, end;
  Shift? shift;
  Map<String, String> jobs = {};
  Set<String> dias = {};
  bool jobChosen = false;
  bool diaChosen = false;
  bool showShiftBreakdown = false;
  ReportRequest? request;

  bool get isRange => kind == ReportKind.range;
  bool get isShift => kind == ReportKind.shift;
  bool get isJob => kind == ReportKind.job;
  bool get diaTables => isRange && rangeMode == _RangeMode.dia;
  bool get jobsFirst => isShift || (isRange && !diaTables);
  bool get singleDate => isShift || (isJob && jobDates == _JobDates.day);

  ReportRequest _request() => ReportRequest(
    kind: kind,
    start: start,
    end: singleDate ? start : end,
    shift: isShift ? shift : null,
    jobs: jobs,
    dias: dias,
    diaTables: diaTables,
    showShiftBreakdown: showShiftBreakdown,
  );

  void update(VoidCallback change) => setState(() {
    change();
    request = null;
  });

  void _resetSelections() {
    jobs = {};
    dias = {};
    jobChosen = diaChosen = false;
  }

  void _setJobs(Map<String, String> selection) {
    if (jobsFirst &&
        (!jobChosen || !setEquals(jobs.keys.toSet(), selection.keys.toSet()))) {
      dias = {};
      diaChosen = false;
    }
    jobs = selection;
    jobChosen = true;
  }

  void _setDias(Set<String> selection) {
    dias = selection;
    diaChosen = true;
  }

  void _selectReport(ReportKind option) {
    if (kind == option) return;
    update(() {
      kind = option;
      rangeMode = _RangeMode.job;
      jobDates = _JobDates.all;
      start = end = null;
      shift = null;
      showShiftBreakdown = false;
      _resetSelections();
    });
  }

  void _discardUnavailable(RowData options) {
    final availableJobs = _jobOptions(options);
    final availableDias = _diaOptions(options).toSet();
    final jobRemoved = jobs.keys.any((id) => !availableJobs.containsKey(id));
    final diaRemoved = dias.any((dia) => !availableDias.contains(dia));
    if (!jobRemoved && !diaRemoved) return;
    update(() {
      if (jobRemoved) {
        jobs.removeWhere((id, _) => !availableJobs.containsKey(id));
        if (jobsFirst) {
          jobChosen = jobs.isNotEmpty;
          dias = {};
          diaChosen = false;
        }
      }
      if (diaRemoved) {
        dias.removeWhere((dia) => !availableDias.contains(dia));
        diaChosen = dias.isNotEmpty;
      }
    });
  }

  Future<void> _selectMultiple({
    required String title,
    required String allLabel,
    required Map<String, String> choices,
    required Set<String> selected,
    required ValueChanged<Set<String>> onChanged,
  }) async {
    final result = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _ReportSelectionsDialog(
        title: title,
        allLabel: allLabel,
        options: choices,
        selected: selected,
      ),
    );
    if (mounted && result != null) update(() => onChanged(result));
  }

  @override
  Widget build(BuildContext context) {
    final validDates = start == null || end == null || !start!.isAfter(end!);
    final datesReady =
        validDates &&
        (!singleDate || start != null) &&
        (!isRange || (start != null && end != null));
    final options = _optionsProvider((
      start: validDates ? start : null,
      end: validDates ? (singleDate ? start : end) : null,
      jobs: jobsFirst ? (jobs.keys.toList()..sort()).join(_separator) : '',
      dias: jobsFirst ? '' : sortedDias(dias).join(_separator),
      shift: isShift && start != null ? shift : null,
      includeDates: singleDate,
    ));
    final choices = isRange && !datesReady
        ? const AsyncData<RowData>({})
        : ref.watch(options);
    if (!isRange || datesReady) {
      ref.listen(options, (_, next) {
        if (next case AsyncData(:final value)) _discardUnavailable(value);
      });
    }
    final availableJobs = _jobOptions(choices.value);
    final availableDias = _diaOptions(choices.value);
    final dates = {
      for (final date
          in (choices.value?['dates'] as List? ?? const []).cast<String>())
        DateTime.parse(date),
    };
    final filters = request;
    final provider = filters == null ? null : _reportProvider(filters);
    final snapshot = provider == null ? null : ref.watch(provider);
    final canGenerate =
        datesReady &&
        (!jobsFirst || (jobChosen && diaChosen)) &&
        choices.hasValue &&
        !choices.isLoading &&
        !choices.hasError &&
        jobs.keys.every(availableJobs.containsKey) &&
        dias.every(availableDias.contains) &&
        snapshot?.isLoading != true;

    return PageBody(
      children: [
        const SectionTitle(
          'Reports',
          detail: 'Review mill production and generate a company PDF.',
        ),
        _ReportCards(selected: kind, onSelected: _selectReport),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (isJob)
                Wrap(
                  spacing: 8,
                  children: [
                    for (final dates in _JobDates.values)
                      ChoiceChip(
                        label: Text(dates.label),
                        selected: jobDates == dates,
                        onSelected: (_) {
                          if (jobDates == dates) return;
                          update(() {
                            jobDates = dates;
                            start = end = null;
                            _resetSelections();
                          });
                        },
                      ),
                  ],
                ),
              if (singleDate)
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    DateField(
                      'Production Date',
                      start,
                      choices.hasValue && !choices.hasError
                          ? (date) => update(() {
                              if (start != date) _resetSelections();
                              start = date;
                            })
                          : null,
                      last: indiaToday(),
                      availableDates: dates,
                    ),
                    if (start != null)
                      IconButton(
                        tooltip: 'Clear production date',
                        onPressed: () => update(() {
                          start = null;
                          _resetSelections();
                        }),
                        icon: const Icon(Icons.close),
                      ),
                  ],
                ),
              if (singleDate && choices.hasValue && dates.isEmpty)
                const Notice('No production dates match these filters.'),
              if (isRange) ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    DateField(
                      'From Date',
                      start,
                      (date) => update(() {
                        if (start != date) _resetSelections();
                        start = date;
                      }),
                      last: indiaToday(),
                    ),
                    DateField(
                      'To Date',
                      end,
                      (date) => update(() {
                        if (end != date) _resetSelections();
                        end = date;
                      }),
                      last: indiaToday(),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final mode in _RangeMode.values)
                      ChoiceChip(
                        label: Text(mode.label),
                        selected: rangeMode == mode,
                        onSelected: (_) {
                          if (mode == rangeMode) return;
                          update(() {
                            rangeMode = mode;
                            _resetSelections();
                          });
                        },
                      ),
                  ],
                ),
              ],
              if (!validDates)
                const Notice('From Date must be on or before To Date.'),
              if (isShift)
                Align(
                  alignment: Alignment.centerLeft,
                  child: SegmentedButton<Shift?>(
                    segments: [
                      for (final value in Shift.values)
                        ButtonSegment(value: value, label: Text(value.label)),
                      const ButtonSegment(value: null, label: Text('Both')),
                    ],
                    selected: {shift},
                    onSelectionChanged: !datesReady
                        ? null
                        : (value) => update(() {
                            if (shift != value.single) _resetSelections();
                            shift = value.single;
                          }),
                  ),
                ),
              if (datesReady ||
                  (singleDate && (!choices.hasValue || choices.hasError)))
                if (choices.isLoading)
                  const LinearProgressIndicator()
                else
                  loadView(choices, (_) {
                    final selectedJobs = jobs.keys
                        .where(availableJobs.containsKey)
                        .toSet();
                    final diaChoices = {
                      for (final dia in availableDias) dia: dia,
                    };
                    final selectedDias = dias.intersection(
                      diaChoices.keys.toSet(),
                    );
                    final diaFilter = !isRange
                        ? SearchPicker(
                            label: 'Select DIA',
                            value: jobsFirst && !diaChosen
                                ? null
                                : selectedDias.firstOrNull ?? '',
                            options: {'': 'All DIA', ...diaChoices},
                            allowClear: false,
                            onChanged: (value) => update(
                              () => _setDias({
                                if (value != null && value.isNotEmpty) value,
                              }),
                            ),
                          )
                        : _MultipleReportFilter(
                            label: jobsFirst && !diaChosen
                                ? 'Select DIA'
                                : selectedDias.isEmpty
                                ? 'All DIA'
                                : sortedDias(selectedDias).join(', '),
                            onPressed: () => _selectMultiple(
                              title: 'Select DIA identifiers',
                              allLabel: 'All DIA',
                              choices: diaChoices,
                              selected: selectedDias,
                              onChanged: _setDias,
                            ),
                          );
                    final jobFilter = isRange
                        ? _MultipleReportFilter(
                            label: jobsFirst && !jobChosen
                                ? 'Select job numbers'
                                : selectedJobs.isEmpty
                                ? 'All Jobs'
                                : selectedJobs
                                      .map((id) => availableJobs[id])
                                      .join(', '),
                            onPressed: () => _selectMultiple(
                              title: 'Select job numbers',
                              allLabel: 'All Jobs',
                              choices: availableJobs,
                              selected: selectedJobs,
                              onChanged: (value) => _setJobs({
                                for (final id in value) id: availableJobs[id]!,
                              }),
                            ),
                          )
                        : SearchPicker(
                            label: 'Select job number',
                            value: jobsFirst && !jobChosen
                                ? null
                                : selectedJobs.firstOrNull ?? '',
                            options: {'': 'All Jobs', ...availableJobs},
                            allowClear: false,
                            onChanged: (value) => update(
                              () => _setJobs({
                                if (value != null && value.isNotEmpty)
                                  value: availableJobs[value]!,
                              }),
                            ),
                          );

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!jobsFirst) diaFilter,
                        jobFilter,
                        if (jobsFirst && jobChosen) diaFilter,
                        if (availableJobs.isEmpty &&
                            (start != null || end != null || dias.isNotEmpty) &&
                            validDates)
                          const Notice('No job numbers match these filters.'),
                      ],
                    );
                  }, () => ref.invalidate(options)),
              if (isJob) ...[
                const SizedBox(height: 8),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    'Show Day and Night Shift Breakdown in PDF',
                  ),
                  value: showShiftBreakdown,
                  onChanged: (value) =>
                      update(() => showShiftBreakdown = value ?? false),
                ),
              ],
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  icon: const Icon(Icons.summarize_outlined),
                  label: const Text('Generate Report'),
                  onPressed: canGenerate
                      ? () => setState(() => request = _request())
                      : null,
                ),
              ),
            ],
          ),
        ),
        if (snapshot != null)
          if (snapshot.isLoading)
            const LinearProgressIndicator()
          else
            loadView(
              snapshot,
              (data) => _ReportResult(data: data),
              () => ref.invalidate(provider!),
            ),
      ],
    );
  }
}

class _ReportCards extends StatelessWidget {
  const _ReportCards({required this.selected, required this.onSelected});
  final ReportKind selected;
  final ValueChanged<ReportKind> onSelected;

  Widget _card(BuildContext context, ReportKind kind) {
    final (
      accent,
      background,
      darkAccent,
      darkBackground,
      icon,
      subtitle,
    ) = switch (kind) {
      ReportKind.job => (
        const Color(0xFF3568A8),
        const Color(0xFFEAF1FC),
        const Color(0xFFA8CCFF),
        const Color(0xFF263B56),
        Icons.assignment_outlined,
        'Job history and production balance.',
      ),
      ReportKind.shift => (
        const Color(0xFF167D78),
        const Color(0xFFE7F4F1),
        const Color(0xFF80D9D2),
        const Color(0xFF203E3D),
        Icons.calendar_today_outlined,
        'Day and night shift production.',
      ),
      ReportKind.range => (
        const Color(0xFF5145A6),
        const Color(0xFFEEEDF9),
        const Color(0xFFC9BEFF),
        const Color(0xFF363154),
        Icons.date_range_outlined,
        'Job-wise and DIA-wise production.',
      ),
    };
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final color = dark ? darkAccent : accent;
    final fill = dark ? darkBackground : background;
    final active = kind == selected;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(
        color: active ? color : color.withValues(alpha: .22),
        width: active ? 2 : 1,
      ),
    );
    return Semantics(
      button: true,
      selected: active,
      child: Material(
        key: ValueKey('report-card-${kind.name}'),
        color: fill,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onSelected(kind),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 28,
                  child: Stack(
                    children: [
                      Icon(icon, color: color, size: 25),
                      if (kind == ReportKind.shift)
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: fill,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(Icons.schedule, color: color, size: 15),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        kind.label,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: color,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(subtitle, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
                if (active) ...[
                  const SizedBox(width: 6),
                  Icon(Icons.check_circle, color: color, size: 19),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final cards = [
        for (final kind in ReportKind.values) _card(context, kind),
      ];
      if (constraints.maxWidth >= 760) {
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, card) in cards.indexed) ...[
                if (index > 0) const SizedBox(width: 12),
                Expanded(child: card),
              ],
            ],
          ),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (index, card) in cards.indexed) ...[
            if (index > 0) const SizedBox(height: 8),
            card,
          ],
        ],
      );
    },
  );
}

class _MultipleReportFilter extends StatelessWidget {
  const _MultipleReportFilter({required this.label, required this.onPressed});
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    icon: const Icon(Icons.search, size: 19),
    label: Text(label, overflow: TextOverflow.ellipsis),
    onPressed: onPressed,
  );
}

class _ReportSelectionsDialog extends StatefulWidget {
  const _ReportSelectionsDialog({
    required this.title,
    required this.allLabel,
    required this.options,
    required this.selected,
  });

  final String title, allLabel;
  final Map<String, String> options;
  final Set<String> selected;

  @override
  State<_ReportSelectionsDialog> createState() =>
      _ReportSelectionsDialogState();
}

class _ReportSelectionsDialogState extends State<_ReportSelectionsDialog> {
  late final selected = {...widget.selected};
  String query = '';

  @override
  Widget build(BuildContext context) {
    final matching = widget.options.entries
        .where((option) => option.value.toLowerCase().contains(query))
        .toList();
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 440,
        height: 335,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                labelText: 'Search',
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: (value) =>
                  setState(() => query = value.trim().toLowerCase()),
            ),
            CheckboxListTile(
              title: Text(widget.allLabel),
              value: selected.isEmpty,
              onChanged: (_) => setState(selected.clear),
            ),
            Expanded(
              child: matching.isEmpty
                  ? const Center(child: Text('No matching records'))
                  : ListView.builder(
                      itemCount: matching.length,
                      itemBuilder: (context, i) {
                        final option = matching[i];
                        return CheckboxListTile(
                          title: Text(option.value),
                          value: selected.contains(option.key),
                          onChanged: (checked) => setState(() {
                            if (checked == true) {
                              selected.add(option.key);
                            } else {
                              selected.remove(option.key);
                            }
                          }),
                        );
                      },
                    ),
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
          onPressed: () => Navigator.pop(context, selected),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

const _noProduction = 'No production records found for the selected filters.';

class _ReportResult extends StatelessWidget {
  const _ReportResult({required this.data});
  final ReportData data;

  @override
  Widget build(BuildContext context) {
    if (!data.canExport) return const Notice(_noProduction);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Panel(
          child: SectionTitle(
            data.request.title,
            detail: data.request.filterLines.join(' · '),
            action: FilledButton.tonalIcon(
              icon: const Icon(Icons.picture_as_pdf_outlined),
              label: const Text('Generate PDF'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => PdfReportScreen(report: data),
                ),
              ),
            ),
          ),
        ),
        if (data.production.isEmpty) const Notice(_noProduction),
        for (final (index, section) in data.sections.indexed) ...[
          const SizedBox(height: 12),
          if (index == 0 || data.sections[index - 1].jobId != section.jobId)
            Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Job ${data.jobs[section.jobId]}',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  for (final (label, value) in data.jobDetails(
                    section.jobId,
                    data
                        .jobProduction(section.jobId)
                        .fold(0, (total, row) => total + row.quantity),
                  ))
                    Text('$label · $value'),
                ],
              ),
            ),
          _ReportTable(
            key: ValueKey((section.jobId, section.title)),
            section: section,
            columns: data.columns,
            numericFrom: ReportData.identityHeaders.length + 2,
          ),
        ],
        const SizedBox(height: 12),
        Panel(
          child: Text(
            '${data.totalLabel} · ${kg(data.period)} kg',
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
      ],
    );
  }
}

class _ReportTable extends StatefulWidget {
  const _ReportTable({
    super.key,
    required this.section,
    required this.columns,
    required this.numericFrom,
  });
  final ReportSection section;
  final List<String> columns;
  final int numericFrom;

  List<List<String>> get records => section.records;

  @override
  State<_ReportTable> createState() => _ReportTableState();
}

class _ReportTableState extends State<_ReportTable> {
  final scroll = ScrollController();
  int page = 0;
  static const size = 20;

  @override
  void didUpdateWidget(covariant _ReportTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (page > 0 && page * size >= widget.records.length) page = 0;
  }

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.section.title, style: theme.textTheme.titleLarge),
          for (final (label, value) in widget.section.details)
            Text('$label · $value'),
          const SizedBox(height: 10),
          Scrollbar(
            controller: scroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: scroll,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(bottom: 10),
              child: DataTable(
                headingRowColor: const WidgetStatePropertyAll(millBlue),
                headingTextStyle: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
                dataRowMaxHeight: 80,
                columns: [
                  for (final (index, title) in widget.columns.indexed)
                    DataColumn(
                      label: Text(title),
                      numeric: index >= widget.numericFrom,
                    ),
                ],
                rows: [
                  for (final (index, row)
                      in widget.records.skip(page * size).take(size).indexed)
                    DataRow(
                      color: index.isEven
                          ? WidgetStatePropertyAll(
                              theme.colorScheme.surfaceContainerHighest
                                  .withValues(alpha: .48),
                            )
                          : null,
                      cells: [
                        for (final cell in row)
                          DataCell(
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 220),
                              child: Tooltip(
                                message: cell,
                                child: Text(
                                  cell,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
          if (widget.records.length > size)
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Text(
                  '${page * size + 1}–${min((page + 1) * size, widget.records.length)} of ${widget.records.length}',
                ),
                IconButton(
                  onPressed: page == 0 ? null : () => setState(() => page--),
                  tooltip: 'Previous page',
                  icon: const Icon(Icons.chevron_left),
                ),
                IconButton(
                  onPressed: (page + 1) * size >= widget.records.length
                      ? null
                      : () => setState(() => page++),
                  tooltip: 'Next page',
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
          if (widget.records.isEmpty) const Text(_noProduction),
          Text(
            'DIA production total · ${kg(widget.section.total)} kg',
            style: theme.textTheme.titleSmall,
          ),
        ],
      ),
    );
  }
}

enum _PdfAction { download, print, share }

class PdfReportScreen extends StatefulWidget {
  const PdfReportScreen({super.key, required this.report});
  final ReportData report;
  @override
  State<PdfReportScreen> createState() => _PdfReportScreenState();
}

class _PdfReportScreenState extends State<PdfReportScreen> {
  late Future<Uint8List> bytes = buildReportPdf(widget.report);
  bool busy = false;

  Future<void> act(_PdfAction action, Uint8List file) async {
    if (busy) return;
    final button = context.findRenderObject();
    final bounds = button is RenderBox && button.hasSize
        ? button.localToGlobal(Offset.zero) & button.size
        : null;
    setState(() => busy = true);
    final name = widget.report.request.filename;
    try {
      switch (action) {
        case _PdfAction.download:
          final bare = name.substring(0, name.length - 4);
          final path = kIsWeb
              ? await FileSaver.instance.saveFile(
                  name: bare,
                  bytes: file,
                  fileExtension: 'pdf',
                  mimeType: MimeType.pdf,
                )
              : await FileSaver.instance.saveAs(
                  name: bare,
                  bytes: file,
                  fileExtension: 'pdf',
                  mimeType: MimeType.pdf,
                );
          if (mounted && path != null && path.isNotEmpty) {
            notify(context, kIsWeb ? 'Download started.' : 'PDF saved.');
          }
        case _PdfAction.print:
          await Printing.layoutPdf(
            name: name,
            onLayout: (_) => file,
            format: reportFormat,
            dynamicLayout: false,
          );
        case _PdfAction.share:
          await SharePlus.instance.share(
            ShareParams(
              files: [XFile.fromData(file, mimeType: 'application/pdf')],
              fileNameOverrides: [name],
              sharePositionOrigin: bounds,
              subject: widget.report.request.title,
            ),
          );
      }
    } catch (_) {
      if (mounted) {
        notify(
          context,
          'The PDF action could not finish. Try again or download the PDF.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('PDF preview')),
    body: SafeArea(
      child: FutureBuilder<Uint8List>(
        future: bytes,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return PageBody(
              children: [
                Notice(
                  'Could not generate the PDF.',
                  action: FilledButton(
                    onPressed: () =>
                        setState(() => bytes = buildReportPdf(widget.report)),
                    child: const Text('Retry'),
                  ),
                ),
              ],
            );
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final file = snapshot.data!;
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 7,
                  children: [
                    FilledButton.icon(
                      onPressed: busy
                          ? null
                          : () => act(_PdfAction.download, file),
                      icon: const Icon(Icons.download_outlined),
                      label: const Text('Download'),
                    ),
                    OutlinedButton.icon(
                      onPressed: busy
                          ? null
                          : () => act(_PdfAction.print, file),
                      icon: const Icon(Icons.print_outlined),
                      label: const Text('Print'),
                    ),
                    OutlinedButton.icon(
                      onPressed: busy
                          ? null
                          : () => act(_PdfAction.share, file),
                      icon: const Icon(Icons.ios_share_outlined),
                      label: const Text('Share'),
                    ),
                  ],
                ),
              ),
              if (busy) const LinearProgressIndicator(),
              Expanded(
                child: PdfPreview(
                  build: (_) async => file,
                  useActions: false,
                  canDebug: false,
                  canChangeOrientation: false,
                  canChangePageFormat: false,
                  initialPageFormat: reportFormat,
                  maxPageWidth: 1040,
                  onError: (context, error) => const Center(
                    child: Text(
                      'Preview is unavailable here. Download the PDF to view it.',
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
