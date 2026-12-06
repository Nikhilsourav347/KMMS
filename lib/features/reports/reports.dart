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

const _all = '';
const _noProduction = 'No production matches the selected filters.';

typedef _PickerScope = ({DateTime? date, String? partyId});

final _productionRevision = revisionsProvider(Dataset.production);
final _registryRevision = revisionsProvider(Dataset.machines);

final _partiesProvider = FutureProvider.autoDispose<List<RowData>>((ref) {
  ref.watch(revisionsProvider(Dataset.jobs).select((value) => value.value));
  return ref
      .watch(repositoryProvider)
      .names('parties')
      .then(
        (parties) => [...parties]
          ..sort(
            (a, b) => cellText(
              a['name'],
            ).toLowerCase().compareTo(cellText(b['name']).toLowerCase()),
          ),
      );
});

final _optionsProvider = FutureProvider.autoDispose
    .family<RowData, _PickerScope>((ref, scope) {
      ref.watch(_productionRevision.select((value) => value.value));
      return ref
          .watch(repositoryProvider)
          .reportOptions(date: scope.date, partyId: scope.partyId);
    });

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  ReportKind kind = ReportKind.job;
  DateTime start = indiaToday();
  DateTime end = indiaToday();
  bool isRange = false;
  bool byDia = false;
  Shift? shift;
  String? partyId;
  String jobId = _all;
  String dia = _all;

  ReportData? report;
  String? error;
  bool loading = false;
  bool outdated = false;
  int generation = 0;

  void _edit(VoidCallback change) => setState(() {
    change();
    generation++;
    report = null;
    error = null;
    loading = outdated = false;
  });

  void _invalidate(AsyncValue<int>? previous, AsyncValue<int> next) {
    if (!next.hasValue || previous?.value == next.value) return;
    if (report == null && !loading) return;
    setState(() {
      generation++;
      report = null;
      loading = false;
      outdated = true;
    });
  }

  void _selectKind(ReportKind selected) {
    if (kind == selected) return;
    _edit(() {
      kind = selected;
      start = end = indiaToday();
      isRange = byDia = false;
      shift = null;
      partyId = null;
      jobId = dia = _all;
    });
  }

  Future<void> _generate(ReportRequest request) async {
    if (loading) return;
    final token = ++generation;
    setState(() {
      report = null;
      error = null;
      outdated = false;
      loading = true;
    });
    try {
      final repository = ref.read(repositoryProvider);
      final [payload, machines] = await Future.wait<Object>([
        repository.productionReport(
          start: request.start,
          end: request.end,
          shift: request.shift,
          partyId: request.partyId,
          jobId: request.jobId,
          dia: request.dia,
        ),
        ref.read(registeredMachinesProvider.future),
      ]);
      if (!mounted || token != generation) return;
      setState(
        () => report = ReportData(
          request,
          payload as RowData,
          generated: DateTime.now(),
          machines: machines as List<RowData>,
        ),
      );
    } catch (e) {
      if (mounted && token == generation) {
        setState(() => error = friendlyError(e));
      }
    } finally {
      if (mounted && token == generation) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(_productionRevision, _invalidate);
    ref.listen(_registryRevision, _invalidate);

    final isJob = kind == ReportKind.job;
    final isParty = kind == ReportKind.party;
    final isShift = kind == ReportKind.shift;
    final parties = isParty ? ref.watch(_partiesProvider) : null;
    final partyNames = {
      for (final party in parties?.value ?? const <RowData>[])
        party['id'] as String: cellText(party['name']),
    };
    final scope = (
      date: isJob ? start : null,
      partyId: isParty ? partyId : null,
    );
    final optionsKey = _optionsProvider(scope);
    final options = isJob || partyNames.containsKey(partyId)
        ? ref.watch(optionsKey)
        : null;
    final payload = options?.value;
    final jobNames = {
      for (final job in rows(payload?['jobs']))
        job['id'] as String: cellText(job['job_number']),
    };
    final ribDias = ref.watch(ribDiasProvider);
    final dias = sortedDias([
      for (final row in rows(payload?['job_dias']))
        if (jobId == _all || row['job_id'] == jobId) row['dia'] as String,
    ], ribDias: ribDias);
    final rangeValid = !isShift || !isRange || !end.isBefore(start);
    final partyValid =
        !isParty ||
        (parties?.isLoading == false &&
            !parties!.hasError &&
            partyNames.containsKey(partyId));
    final jobValid =
        options?.isLoading == false &&
        !options!.hasError &&
        jobNames.isNotEmpty &&
        (jobId == _all || jobNames.containsKey(jobId));
    final valid =
        rangeValid &&
        partyValid &&
        (isShift ||
            (jobValid && (!isJob || dia == _all || dias.contains(dia))));
    final request = ReportRequest(
      kind: kind,
      start: isParty ? null : start,
      end: isParty
          ? null
          : isShift && isRange
          ? end
          : start,
      isRange: isShift && isRange,
      shift: isShift ? shift : null,
      partyId: isParty ? partyId : null,
      partyName: isParty ? partyNames[partyId] : null,
      jobId: jobId == _all ? null : jobId,
      jobNumber: jobNames[jobId],
      dia: dia == _all ? null : dia,
      byDia: isShift && byDia,
    );

    final generated = report;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1200),
        child: ListView(
          padding: const EdgeInsets.all(18),
          children: [
            _ReportCards(selected: kind, onSelected: _selectKind),
            const SizedBox(height: 22),
            _ReportPanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isJob) ...[
                    DateField(
                      'Production Date',
                      start,
                      (date) => _edit(() {
                        start = date;
                        jobId = dia = _all;
                      }),
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (isParty) ...[
                    loadView(
                      parties!,
                      (_) => _ReportPicker(
                        label: 'Party Name',
                        placeholder: 'Select Party Name',
                        value: partyId,
                        options: partyNames,
                        onChanged: (value) => _edit(() {
                          partyId = value;
                          jobId = _all;
                        }),
                      ),
                      () => ref.invalidate(_partiesProvider),
                    ),
                    if (parties.value?.isEmpty == true)
                      const Text('No parties are registered.'),
                    const SizedBox(height: 14),
                  ],
                  if (!isShift) ...[
                    if (options?.hasError == true)
                      Notice(
                        friendlyError(options!.error!),
                        action: TextButton(
                          onPressed: () => ref.invalidate(optionsKey),
                          child: const Text('Retry'),
                        ),
                      ),
                    if (options?.isLoading == true)
                      const LinearProgressIndicator(),
                    _ReportPicker(
                      label: 'Job Number',
                      placeholder: 'Select Job Number',
                      value: jobId,
                      options: {
                        if (jobNames.isNotEmpty) _all: 'All Jobs',
                        ...jobNames,
                      },
                      onChanged: (value) => _edit(() {
                        jobId = value;
                        dia = _all;
                      }),
                    ),
                    if (options?.hasValue == true && jobNames.isEmpty)
                      Text(
                        isJob
                            ? 'No jobs recorded production on this date.'
                            : 'No jobs belong to this party.',
                      ),
                    const SizedBox(height: 14),
                  ],
                  if (isJob) ...[
                    _ReportPicker(
                      label: 'DIA',
                      placeholder: 'Select DIA',
                      value: dia,
                      options: {
                        if (dias.isNotEmpty) _all: 'All DIA',
                        for (final item in dias) item: item,
                      },
                      onChanged: (value) => _edit(() => dia = value),
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (isParty && dias.isNotEmpty) ...[
                    _TintBlock(
                      teal: true,
                      child: Text('Associated DIA · ${dias.join(', ')}'),
                    ),
                    const SizedBox(height: 14),
                  ],
                  if (isShift) ...[
                    _ChoiceField(
                      label: 'Date Type',
                      options: const {false: 'Single Date', true: 'Date Range'},
                      value: isRange,
                      onChanged: (value) => _edit(() {
                        isRange = value;
                        end = start;
                      }),
                    ),
                    const SizedBox(height: 14),
                    DateField(
                      isRange ? 'From Date' : 'Production Date',
                      start,
                      (value) => _edit(() => start = value),
                    ),
                    if (isRange) ...[
                      const SizedBox(height: 14),
                      DateField(
                        'To Date',
                        end,
                        (value) => _edit(() => end = value),
                      ),
                      if (!rangeValid)
                        Text(
                          'To Date must be on or after From Date.',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                    ],
                    const SizedBox(height: 14),
                    _ChoiceField<Shift?>(
                      label: 'Shift',
                      options: const {
                        Shift.morning: 'Day',
                        Shift.night: 'Night',
                        null: 'Both',
                      },
                      value: shift,
                      onChanged: (value) => _edit(() => shift = value),
                    ),
                    const SizedBox(height: 14),
                    _ChoiceField(
                      label: 'Report Grouping',
                      options: const {false: 'Job-wise', true: 'DIA-wise'},
                      value: byDia,
                      onChanged: (value) => _edit(() => byDia = value),
                    ),
                    const SizedBox(height: 14),
                  ],
                  FilledButton(
                    onPressed: valid && !loading
                        ? () => _generate(request)
                        : null,
                    child: const Text('Generate Report'),
                  ),
                  if (loading) ...[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(
                      semanticsLabel: 'Generating report',
                    ),
                  ],
                ],
              ),
            ),
            if (outdated)
              const Notice(
                'Production data changed. Generate the report again.',
              ),
            if (error case final message?) Notice(message),
            if (generated != null) ...[
              const SizedBox(height: 22),
              ..._reportWidgets(generated),
              if (generated.canExport) ...[
                const SizedBox(height: 22),
                FilledButton.icon(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PdfReportScreen(report: generated),
                    ),
                  ),
                  icon: const Icon(Icons.picture_as_pdf_outlined),
                  label: const Text('Generate PDF'),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _ReportCards extends StatelessWidget {
  const _ReportCards({required this.selected, required this.onSelected});
  final ReportKind selected;
  final ValueChanged<ReportKind> onSelected;

  Widget _card(BuildContext context, ReportKind kind) {
    final (accent, fill, darkAccent, darkFill, icon, subtitle) = switch (kind) {
      ReportKind.job => (
        millBlue,
        const Color(0xFFEAF1FC),
        const Color(0xFFA8CCFF),
        const Color(0xFF263B56),
        Icons.assignment_outlined,
        'Specific job and date production',
      ),
      ReportKind.party => (
        const Color(0xFF167D78),
        const Color(0xFFE7F4F1),
        const Color(0xFF80D9D2),
        const Color(0xFF203E3D),
        Icons.groups_outlined,
        'Party, job and DIA production details',
      ),
      ReportKind.shift => (
        const Color(0xFF5145A6),
        const Color(0xFFEEEDF9),
        const Color(0xFFC9BEFF),
        const Color(0xFF363154),
        Icons.date_range_outlined,
        'Single date or date range production',
      ),
    };
    final dark = Theme.of(context).brightness == Brightness.dark;
    final color = dark ? darkAccent : accent;
    final active = selected == kind;
    return Semantics(
      button: true,
      selected: active,
      child: Material(
        key: ValueKey('report-card-${kind.name}'),
        color: dark ? darkFill : fill,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: active
                ? color
                : dark
                ? Theme.of(context).colorScheme.outlineVariant
                : const Color(0xFFE2E8F0),
            width: active ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => onSelected(kind),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: accent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: Colors.white, size: 23),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        kind.label,
                        style: TextStyle(
                          color: color,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 13,
                          color: dark
                              ? const Color(0xFFC3CDDA)
                              : const Color(0xFF64748B),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                if (active)
                  Icon(Icons.check_circle, color: color, size: 20)
                else
                  const SizedBox(width: 20),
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
      const gap = SizedBox(width: 12, height: 12);
      if (constraints.maxWidth >= 870 &&
          MediaQuery.textScalerOf(context).scale(18) <= 21) {
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, card) in cards.indexed) ...[
                if (i != 0) gap,
                Expanded(child: card),
              ],
            ],
          ),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, card) in cards.indexed) ...[if (i != 0) gap, card],
        ],
      );
    },
  );
}

class _ReportPanel extends StatelessWidget {
  const _ReportPanel({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: dark ? theme.colorScheme.surface : Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: dark
              ? theme.colorScheme.outlineVariant
              : const Color(0xFFE2E8F0),
        ),
      ),
      child: child,
    );
  }
}

class _ReportPicker extends StatelessWidget {
  const _ReportPicker({
    required this.label,
    required this.placeholder,
    required this.value,
    required this.options,
    required this.onChanged,
  });
  final String label, placeholder;
  final String? value;
  final Map<String, String> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(label, style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: 4),
      SearchPicker(
        label: label,
        options: options,
        value: value,
        placeholder: placeholder,
        enabled: options.isNotEmpty,
        allowClear: false,
        onChanged: (value) {
          if (value != null) onChanged(value);
        },
      ),
    ],
  );
}

class _ChoiceField<T> extends StatelessWidget {
  const _ChoiceField({
    required this.label,
    required this.options,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final Map<T, String> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: 4),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final option in options.entries)
            ChoiceChip(
              key: ValueKey(option.value),
              label: Text(option.value),
              selected: option.key == value,
              onSelected: (selected) {
                if (selected) onChanged(option.key);
              },
            ),
        ],
      ),
    ],
  );
}

class _TintBlock extends StatelessWidget {
  const _TintBlock({this.teal = false, required this.child});
  final bool teal;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: teal
            ? (dark ? const Color(0xFF203E3D) : const Color(0xFFE7F4F1))
            : (dark ? const Color(0xFF263B56) : const Color(0xFFEAF1FC)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: child,
    );
  }
}

Iterable<Widget> _reportWidgets(ReportData report) sync* {
  yield _ReportPanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          report.request.title,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        Text(report.request.filterLines.join('  •  ')),
        const SizedBox(height: 12),
        _TintBlock(
          child: Text(
            'Total selected production · ${kg(report.period)} kg',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
      ],
    ),
  );
  if (report.production.isEmpty) yield const Notice(_noProduction);
  if (report.request.byDia) {
    final jobsByDia = <String, List<(ReportJob, ReportSection)>>{};
    for (final job in report.jobs) {
      for (final section in job.sections) {
        (jobsByDia[section.dia] ??= []).add((job, section));
      }
    }
    for (final section in report.diaSections) {
      yield const SizedBox(height: 14);
      yield _ReportPanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _DiaHeading(section.title),
            for (final (job, jobSection)
                in jobsByDia[section.dia] ??
                    const <(ReportJob, ReportSection)>[]) ...[
              const SizedBox(height: 10),
              _Details(job.details(screen: true, section: jobSection)),
            ],
            _SectionTable(
              key: ValueKey(section),
              section: section,
              columns: report.columns,
              numericFrom: 6,
              showHeading: false,
            ),
          ],
        ),
      );
    }
  } else {
    for (final job in report.jobs) {
      yield const SizedBox(height: 20);
      yield _ReportPanel(child: _Details(job.details(screen: true)));
      for (final section in job.sections) {
        yield const SizedBox(height: 14);
        yield _ReportPanel(
          child: _SectionTable(
            key: ValueKey(section),
            section: section,
            columns: report.columns,
            numericFrom: 6,
          ),
        );
      }
    }
  }
}

class _Details extends StatelessWidget {
  const _Details(this.details);
  final List<(String, String)> details;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final columns = width >= 640
          ? 3
          : width >= 340
          ? 2
          : 1;
      return Wrap(
        spacing: 12,
        runSpacing: 8,
        children: [
          for (final (label, value) in details)
            SizedBox(
              width: (width - (columns - 1) * 12) / columns,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).brightness == Brightness.dark
                          ? const Color(0xFFC3CDDA)
                          : const Color(0xFF64748B),
                    ),
                  ),
                  Text(
                    value,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
        ],
      );
    },
  );
}

class _DiaHeading extends StatelessWidget {
  const _DiaHeading(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => _TintBlock(
    child: Text(title, style: Theme.of(context).textTheme.titleMedium),
  );
}

class _SectionTable extends StatefulWidget {
  const _SectionTable({
    super.key,
    required this.section,
    required this.columns,
    required this.numericFrom,
    this.showHeading = true,
  });
  final ReportSection section;
  final List<String> columns;
  final int numericFrom;
  final bool showHeading;

  @override
  State<_SectionTable> createState() => _SectionTableState();
}

class _SectionTableState extends State<_SectionTable> {
  static const size = 20;
  final scroll = ScrollController();
  int page = 0;

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final records = widget.section.records;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showHeading) _DiaHeading(widget.section.title),
        for (final p in widget.section.programs)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '${p.label} · ${p.design} · Loop length ${p.loop} · Ordered ${kg(p.ordered)} kg'
              ' · Cumulative ${kg(p.produced)} kg · Balance ${kg(p.balance)} kg',
            ),
          ),
        const SizedBox(height: 10),
        if (records.isEmpty)
          const Text('No production in this DIA section.')
        else
          Scrollbar(
            controller: scroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: scroll,
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.only(bottom: 10),
              child: DataTable(
                headingRowColor: WidgetStatePropertyAll(
                  theme.brightness == Brightness.dark
                      ? const Color(0xFF263B56)
                      : const Color(0xFFEAF1FC),
                ),
                headingTextStyle: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: theme.brightness == Brightness.dark
                      ? theme.colorScheme.onSurface
                      : const Color(0xFF1E293B),
                ),
                dataRowMinHeight: 40,
                dataRowMaxHeight: double.infinity,
                horizontalMargin: 12,
                columnSpacing: 20,
                columns: [
                  for (final (index, title) in widget.columns.indexed)
                    DataColumn(
                      label: Text(title),
                      numeric: index >= widget.numericFrom,
                    ),
                ],
                rows: [
                  for (final (index, row)
                      in records.skip(page * size).take(size).indexed)
                    DataRow(
                      color: index.isOdd
                          ? WidgetStatePropertyAll(
                              theme.colorScheme.surfaceContainerHighest
                                  .withValues(alpha: .26),
                            )
                          : null,
                      cells: [
                        for (final cell in row)
                          DataCell(
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 220),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 6,
                                ),
                                child: Text(cell),
                              ),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        if (records.length > size)
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Text(
                '${page * size + 1}–${min((page + 1) * size, records.length)} of ${records.length}',
              ),
              IconButton(
                onPressed: page == 0 ? null : () => setState(() => page--),
                tooltip: 'Previous page',
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                onPressed: (page + 1) * size >= records.length
                    ? null
                    : () => setState(() => page++),
                tooltip: 'Next page',
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        const SizedBox(height: 8),
        Text(
          'DIA production total · ${kg(widget.section.total)} kg',
          style: theme.textTheme.titleSmall,
        ),
      ],
    );
  }
}

enum _PdfAction { download, print, share }

class PdfReportScreen extends ConsumerStatefulWidget {
  const PdfReportScreen({super.key, required this.report});
  final ReportData report;
  @override
  ConsumerState<PdfReportScreen> createState() => _PdfReportScreenState();
}

class _PdfReportScreenState extends ConsumerState<PdfReportScreen> {
  late Future<Uint8List> bytes = buildReportPdf(widget.report);
  bool busy = false;
  bool outdated = false;

  void _invalidate(AsyncValue<int>? previous, AsyncValue<int> next) {
    if (!outdated && next.hasValue && previous?.value != next.value) {
      setState(() => outdated = true);
    }
  }

  Future<void> act(_PdfAction action, Uint8List file) async {
    if (busy || outdated) return;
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
            format: reportFormat(widget.report.request),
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
  Widget build(BuildContext context) {
    ref.listen(_productionRevision, _invalidate);
    ref.listen(_registryRevision, _invalidate);
    return Scaffold(
      appBar: AppBar(title: const Text('PDF preview')),
      body: SafeArea(
        child: outdated
            ? const PageBody(
                children: [
                  Notice(
                    'Production data changed. Return to Reports and generate the report again.',
                  ),
                ],
              )
            : FutureBuilder<Uint8List>(
                future: bytes,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return PageBody(
                      children: [
                        Notice(
                          'Could not generate the PDF.',
                          action: FilledButton(
                            onPressed: () => setState(
                              () => bytes = buildReportPdf(widget.report),
                            ),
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
                          initialPageFormat: reportFormat(
                            widget.report.request,
                          ),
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
}
