import 'dart:math';

import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/domain.dart';
import '../../core/production_widgets.dart';
import '../../core/repository.dart';
import '../../core/theme.dart';
import '../../core/widgets.dart';
import 'pdf_report.dart';
import 'report_model.dart';

const _all = '';
const _noProduction = 'No production matches the selected filters.';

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
    .family<RowData, ({String partyId, DateTime? date})>((ref, filters) {
      ref.watch(_productionRevision.select((value) => value.value));
      return ref
          .watch(repositoryProvider)
          .reportOptions(partyId: filters.partyId, date: filters.date);
    });

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  ReportKind kind = ReportKind.job;
  DateTime? jobDate;
  DateTime start = indiaToday();
  DateTime end = indiaToday();
  bool isRange = false;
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
      jobDate = null;
      start = end = indiaToday();
      isRange = false;
      shift = null;
      partyId = null;
      jobId = dia = _all;
    });
  }

  void _selectJobDate(DateTime? date) {
    if (date == jobDate) return;
    _edit(() {
      jobDate = date;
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
        if (request.isShift)
          Future.value(const <RowData>[])
        else
          ref.read(registeredMachinesProvider.future),
      ]);
      if (!mounted || token != generation) return;
      setState(
        () => report = ReportData(
          request,
          payload as RowData,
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
    if (kind == ReportKind.job) ref.listen(_registryRevision, _invalidate);

    final isJob = kind == ReportKind.job;
    final parties = isJob ? ref.watch(_partiesProvider) : null;
    final partyNames = {
      for (final party in parties?.value ?? const <RowData>[])
        party['id'] as String: cellText(party['name']),
    };
    final selectedParty = partyId;
    final optionsKey =
        selectedParty != null && partyNames.containsKey(selectedParty)
        ? _optionsProvider((partyId: selectedParty, date: jobDate))
        : null;
    final options = optionsKey == null ? null : ref.watch(optionsKey);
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
    final rangeValid = !isRange || !end.isBefore(start);
    final partyValid =
        parties?.isLoading == false &&
        !parties!.hasError &&
        partyNames.containsKey(selectedParty);
    final jobValid =
        options?.isLoading == false &&
        !options!.hasError &&
        jobNames.isNotEmpty &&
        (jobId == _all || jobNames.containsKey(jobId));
    final valid = isJob
        ? partyValid && jobValid && (dia == _all || dias.contains(dia))
        : rangeValid;
    final request = isJob
        ? ReportRequest(
            kind: kind,
            start: jobDate,
            end: jobDate,
            partyId: selectedParty,
            partyName: partyNames[selectedParty],
            jobId: jobId == _all ? null : jobId,
            jobNumber: jobNames[jobId],
            dia: dia == _all ? null : dia,
          )
        : ReportRequest(
            kind: kind,
            start: start,
            end: isRange ? end : start,
            isRange: isRange,
            shift: shift,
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
                    _ChoiceField(
                      label: 'Production Date',
                      options: const {
                        false: 'All Dates',
                        true: 'Specific Date',
                      },
                      value: jobDate != null,
                      onChanged: (specific) =>
                          _selectJobDate(specific ? indiaToday() : null),
                    ),
                    if (jobDate != null) ...[
                      const SizedBox(height: 14),
                      DateField(
                        'Select Production Date',
                        jobDate,
                        _selectJobDate,
                      ),
                    ],
                    const SizedBox(height: 14),
                    loadView(
                      parties!,
                      (_) => _ReportPicker(
                        label: 'Party Name',
                        placeholder: 'Select Party Name',
                        value: partyId,
                        options: partyNames,
                        onChanged: (value) => _edit(() {
                          partyId = value;
                          jobId = dia = _all;
                        }),
                      ),
                      () => ref.invalidate(_partiesProvider),
                    ),
                    if (parties.value?.isEmpty == true)
                      const Text('No parties are registered.'),
                    const SizedBox(height: 14),
                    if (options?.hasError == true)
                      Notice(
                        friendlyError(options!.error!),
                        action: TextButton(
                          onPressed: () => ref.invalidate(optionsKey!),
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
                        jobDate == null
                            ? 'No jobs belong to this party.'
                            : 'No jobs recorded production for this party on the selected date.',
                      ),
                    const SizedBox(height: 14),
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
                  ] else ...[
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
                  ],
                  FilledButton(
                    onPressed: valid && !loading
                        ? () => _generate(request)
                        : null,
                    child: const Text('Generate Report'),
                  ),
                  if (generated != null && generated.canExport) ...[
                    const SizedBox(height: 12),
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
              _ReportDocument(generated),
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
        'Party, job and DIA production history.',
      ),
      ReportKind.shift => (
        const Color(0xFF167D78),
        const Color(0xFFE7F4F1),
        const Color(0xFF80D9D2),
        const Color(0xFF203E3D),
        Icons.calendar_today_outlined,
        'Daily and date range production by DIA.',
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
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Icon(icon, color: Colors.white, size: 23),
                      if (kind == ReportKind.shift)
                        Positioned(
                          right: 6,
                          bottom: 6,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: accent,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.schedule,
                              color: Colors.white,
                              size: 14,
                            ),
                          ),
                        ),
                    ],
                  ),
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

class _ReportDocument extends StatelessWidget {
  const _ReportDocument(this.report);
  final ReportData report;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 12,
    children: [
      ColoredBox(
        color: millBlue,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              const Logo(size: 34),
              Expanded(
                child: Column(
                  spacing: 3,
                  children: [
                    Text(
                      companyName.toUpperCase(),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      report.request.kind.heading,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 34),
            ],
          ),
        ),
      ),
      _ReportStrip(child: Text(report.request.filters.join('   |   '))),
      if (report.sections.isEmpty) const Notice(_noProduction),
      for (final section in report.sections)
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _ReportStrip(heading: true, child: Text(section.title)),
            if (section.info.isNotEmpty) ...[
              _ReportTable(rows: _fields(section.info), widths: const [1, 2]),
              const SizedBox(height: 8),
            ],
            if (section.records.isEmpty)
              const _ReportTable(
                rows: [
                  ['No Production'],
                ],
                widths: [1],
              )
            else
              _RecordTable(
                key: ObjectKey(section),
                report: report,
                records: section.records,
              ),
            if (section.summary.isNotEmpty) ...[
              const SizedBox(height: 8),
              _ReportTable(
                rows: _fields(section.summary),
                columns: const ['Particulars', 'Details'],
                widths: const [2, 1],
                summary: true,
              ),
            ],
            if (section.reason case final reason?)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Completion reason: $reason'),
              ),
            for (final total in section.shiftTotals) _ReportTotal(total),
            if (section.dailyTotal case final total?) _ReportTotal(total),
          ],
        ),
      if (report.canExport) _ReportTotal(report.grandTotal, grand: true),
    ],
  );

  List<List<String>> _fields(List<ReportField> fields) => [
    for (final (label, value) in fields) [label, value],
  ];
}

class _ReportStrip extends StatelessWidget {
  const _ReportStrip({
    required this.child,
    this.heading = false,
    this.grand = false,
  });
  final Widget child;
  final bool heading, grand;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final background = grand
        ? millBlue
        : heading
        ? (dark ? const Color(0xFF20374F) : const Color(0xFFEAF1FC))
        : (dark ? theme.colorScheme.surfaceContainerHighest : softCream);
    return ColoredBox(
      color: background,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: DefaultTextStyle.merge(
          style: TextStyle(
            color: grand
                ? Colors.white
                : heading
                ? theme.colorScheme.primary
                : theme.colorScheme.onSurface,
            fontWeight: heading || grand ? FontWeight.bold : null,
          ),
          child: child,
        ),
      ),
    );
  }
}

class _ReportTotal extends StatelessWidget {
  const _ReportTotal(this.total, {this.grand = false});
  final ReportTotal total;
  final bool grand;

  @override
  Widget build(BuildContext context) => _ReportStrip(
    grand: grand,
    child: Row(
      children: [
        Expanded(
          child: Text(
            total.$1,
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '${kg(total.$2)} kg',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
      ],
    ),
  );
}

class _RecordTable extends StatefulWidget {
  const _RecordTable({super.key, required this.report, required this.records});
  final ReportData report;
  final List<List<String>> records;

  @override
  State<_RecordTable> createState() => _RecordTableState();
}

class _RecordTableState extends State<_RecordTable> {
  static const pageSize = 25;
  final scroll = ScrollController();
  int page = 0;

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final records = widget.records;
    final start = page * pageSize;
    final end = min(start + pageSize, records.length);
    final report = widget.report;
    return Column(
      children: [
        LayoutBuilder(
          builder: (context, bounds) {
            final width = max(
              bounds.maxWidth,
              report.request.isShift ? 560.0 : 510.0,
            );
            return Scrollbar(
              controller: scroll,
              thumbVisibility: width > bounds.maxWidth,
              child: SingleChildScrollView(
                controller: scroll,
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.only(
                  bottom: width > bounds.maxWidth ? 8 : 0,
                ),
                child: SizedBox(
                  width: width,
                  child: _ReportTable(
                    rows: records.sublist(start, end),
                    columns: report.columns,
                    widths: report.columnWeights,
                    numericFrom: report.numericFrom,
                  ),
                ),
              ),
            );
          },
        ),
        if (records.length > pageSize)
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Text('${start + 1}–$end of ${records.length}'),
              IconButton(
                onPressed: page == 0 ? null : () => setState(() => page--),
                tooltip: 'Previous page',
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                onPressed: end == records.length
                    ? null
                    : () => setState(() => page++),
                tooltip: 'Next page',
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
      ],
    );
  }
}

class _ReportTable extends StatelessWidget {
  const _ReportTable({
    required this.rows,
    required this.widths,
    this.columns,
    this.numericFrom,
    this.summary = false,
  });
  final List<List<String>> rows;
  final List<double> widths;
  final List<String>? columns;
  final int? numericFrom;
  final bool summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final border = dark
        ? theme.colorScheme.outlineVariant
        : const Color(0xFFDCE4EE);
    final heading = dark
        ? theme.colorScheme.surfaceContainerHighest
        : const Color(0xFFF1F5F9);
    final background = dark ? theme.colorScheme.surface : Colors.white;

    TableRow row(List<String> cells, {bool header = false}) => TableRow(
      decoration: BoxDecoration(color: header ? heading : background),
      children: [
        for (final (index, value) in cells.indexed)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Text(
              value,
              textAlign:
                  (numericFrom != null && index >= numericFrom!) ||
                      (summary && index == 1 && value.endsWith(' kg'))
                  ? TextAlign.right
                  : TextAlign.left,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: header || (summary && index == 1)
                    ? FontWeight.bold
                    : null,
                color: summary && !header && index == 1
                    ? _summaryColor(cells.first, value, theme)
                    : null,
              ),
            ),
          ),
      ],
    );
    return Table(
      border: TableBorder.all(color: border),
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      columnWidths: {
        for (final (index, width) in widths.indexed)
          index: FlexColumnWidth(width),
      },
      children: [
        if (columns case final headers?) row(headers, header: true),
        for (final cells in rows) row(cells),
      ],
    );
  }

  Color? _summaryColor(String label, String value, ThemeData theme) {
    final dark = theme.brightness == Brightness.dark;
    return switch ((label, value)) {
      ('Completion Status', 'Completed') =>
        dark ? const Color(0xFF91E6AD) : completionGreen,
      ('Completion Status', 'Pending') || ('Accepted Production Shortage', _) =>
        dark ? const Color(0xFFFAD68A) : productionAmber,
      ('Excess Production' || 'Completion Status', _) =>
        theme.colorScheme.primary,
      _ => null,
    };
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
    if (!widget.report.request.isShift) {
      ref.listen(_registryRevision, _invalidate);
    }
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
