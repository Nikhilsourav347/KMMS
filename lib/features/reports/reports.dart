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
          ? ref.watch(registeredMachinesProvider).value ?? const <RowData>[]
          : const <RowData>[];

      final RowData result;
      if (filters.kind == ReportKind.range) {
        result = await repository.rangeReport(
          filters.start!,
          filters.end!,
          jobIds: filters.jobs.keys,
          dias: filters.dias,
        );
      } else {
        result = await repository.report(
          start: filters.start,
          end: filters.end,
          jobId: filters.kind == ReportKind.job
              ? filters.jobs.keys.single
              : null,
        );
      }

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
        machines: machines,
      );
    });

final _periodDiasProvider = FutureProvider.autoDispose
    .family<List<String>, (DateTime, DateTime)>((ref, period) {
      ref.watch(
        revisionsProvider(Dataset.production).select((update) => update.value),
      );
      return ref.watch(repositoryProvider).reportDias(period.$1, period.$2);
    });

final _jobProgramDiasProvider =
    FutureProvider.autoDispose<List<({String jobId, String dia})>>((ref) {
      ref.watch(
        revisionsProvider(Dataset.jobs).select((update) => update.value),
      );
      return ref.watch(repositoryProvider).jobProgramDias();
    });

enum _RangeMode {
  job('Job Number-wise'),
  dia('DIA-wise');

  const _RangeMode(this.label);
  final String label;
}

enum _JobStatus {
  ongoing('Ongoing'),
  completed('Completed'),
  archived('Archived');

  const _JobStatus(this.label);
  final String label;

  bool matches(RowData job) => switch (this) {
    ongoing => job['archived_at'] == null && job['completed'] != true,
    completed => job['completed'] == true,
    archived => job['archived_at'] != null,
  };
}

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  ReportKind kind = ReportKind.job;
  _RangeMode rangeMode = _RangeMode.job;
  DateTime start = indiaToday();
  DateTime end = indiaToday();
  Shift? shift = Shift.morning;
  String? jobDia;
  String? jobId;
  _JobStatus jobStatus = _JobStatus.ongoing;
  Set<String> selections = {};
  bool showShiftBreakdown = false;
  ReportRequest? request;

  void update(VoidCallback change) => setState(() {
    change();
    if (kind == ReportKind.shift) {
      final today = indiaToday();
      if (start.isAfter(today)) start = today;
      request = ReportRequest(
        kind: kind,
        start: start,
        end: start,
        shift: shift,
      );
    } else {
      request = null;
    }
  });

  @override
  Widget build(BuildContext context) {
    final range = kind == ReportKind.range;
    final jobReport = kind == ReportKind.job;
    final shiftReport = kind == ReportKind.shift;
    final rangeByJob = range && rangeMode == _RangeMode.job;
    final useDias = range && rangeMode == _RangeMode.dia;
    final validDates = !range || !start.isAfter(end);
    final jobProgramDias = jobReport
        ? ref.watch(_jobProgramDiasProvider)
        : const AsyncData(<({String jobId, String dia})>[]);
    final links = jobProgramDias.value ?? const [];
    final jobDiaChoices = {
      for (final dia in sortedDias(links.map((link) => link.dia))) dia: dia,
    };
    final hasSelectedDia = jobDiaChoices.containsKey(jobDia);
    final matchingJobIds = {
      for (final link in links)
        if (link.dia == jobDia) link.jobId,
    };
    final jobs = rangeByJob || (jobReport && hasSelectedDia)
        ? ref.watch(jobsProvider)
        : const AsyncData(<RowData>[]);
    final availableJobs = (jobs.value ?? const <RowData>[]).where((job) {
      if (jobReport) {
        return matchingJobIds.contains(job['id']) && jobStatus.matches(job);
      }
      return job['job_date'] == null ||
          (job['job_date'] as String).compareTo(isoDate(end)) <= 0;
    });
    final jobChoices = {
      for (final job in availableJobs)
        job['id'] as String: job['job_number'] as String,
    };
    final pickedJob = availableJobs
        .where((job) => job['id'] == jobId)
        .firstOrNull;
    final period = (start, end);
    final active = useDias
        ? ref.watch(activeDiasProvider)
        : const AsyncData(<String>[]);
    final historical = useDias && validDates
        ? ref.watch(_periodDiasProvider(period))
        : const AsyncData(<String>[]);
    final diaChoices = {
      for (final dia in sortedDias([...?active.value, ...?historical.value]))
        dia: dia,
    };
    final choices = useDias ? diaChoices : jobChoices;
    final selected = choices.keys.where(selections.contains).toSet();
    final filters = request;
    final provider = filters == null ? null : _reportProvider(filters);
    final snapshot = provider == null ? null : ref.watch(provider);
    final canGenerate =
        validDates &&
        (!jobReport ||
            (pickedJob != null &&
                !jobProgramDias.hasError &&
                !jobs.hasError &&
                !jobProgramDias.isLoading &&
                !jobs.isLoading)) &&
        (!range || selected.isNotEmpty) &&
        snapshot?.isLoading != true;

    return PageBody(
      children: [
        const SectionTitle(
          'Reports',
          detail: 'Review mill production and generate a company PDF.',
        ),
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final option in ReportKind.values)
                    ChoiceChip(
                      label: Text(option.label),
                      selected: kind == option,
                      onSelected: (_) {
                        if (kind == option) return;
                        update(() {
                          kind = option;
                          rangeMode = _RangeMode.job;
                          jobDia = null;
                          jobId = null;
                          jobStatus = _JobStatus.ongoing;
                          selections = {};
                        });
                      },
                    ),
                ],
              ),
              const SizedBox(height: 14),
              if (!jobReport)
                Wrap(
                  spacing: 9,
                  runSpacing: 9,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    DateField(
                      range ? 'From Date' : 'Production Date',
                      start,
                      (date) => update(() => start = date),
                      last: range ? null : indiaToday(),
                    ),
                    if (range)
                      DateField(
                        'To Date',
                        end,
                        (date) => update(() => end = date),
                      ),
                    if (shiftReport)
                      SegmentedButton<Shift?>(
                        segments: [
                          for (final value in Shift.values)
                            ButtonSegment(
                              value: value,
                              label: Text(value.label),
                            ),
                          const ButtonSegment(value: null, label: Text('Both')),
                        ],
                        selected: {shift},
                        onSelectionChanged: (value) =>
                            update(() => shift = value.single),
                      ),
                  ],
                ),
              if (!validDates) ...[
                const SizedBox(height: 8),
                const Notice('From Date must be on or before To Date.'),
              ],
              if (range) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final mode in _RangeMode.values)
                      ChoiceChip(
                        label: Text(mode.label),
                        selected: rangeMode == mode,
                        onSelected: (_) {
                          if (rangeMode == mode) return;
                          update(() {
                            rangeMode = mode;
                            selections = {};
                          });
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                if (rangeByJob && (jobs.isLoading || jobs.hasError))
                  loadView(
                    jobs,
                    (_) => const SizedBox.shrink(),
                    () => ref.invalidate(jobsProvider),
                  ),
                if (useDias && (historical.hasError || active.hasError))
                  Notice(
                    'Some DIA options could not be loaded.',
                    action: TextButton(
                      onPressed: () {
                        ref.invalidate(_periodDiasProvider(period));
                        ref.invalidate(registeredMachinesProvider);
                      },
                      child: const Text('Retry'),
                    ),
                  ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.search, size: 19),
                    label: Text(
                      useDias ? 'Select DIA identifiers' : 'Select job numbers',
                    ),
                    onPressed: !validDates || choices.isEmpty
                        ? null
                        : () async {
                            final result = await showDialog<Set<String>>(
                              context: context,
                              builder: (_) => _ReportSelectionsDialog(
                                byDia: useDias,
                                options: choices,
                                selected: selected,
                              ),
                            );
                            if (mounted && result != null) {
                              update(() => selections = result);
                            }
                          },
                  ),
                ),
                if (selected.isNotEmpty)
                  Text(
                    selected.map((key) => choices[key]!).join(', '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
              if (jobReport) ...[
                loadView(
                  jobProgramDias,
                  (_) => jobDiaChoices.isEmpty
                      ? const Notice('No job program DIAs are available.')
                      : SearchPicker(
                          label: 'Select DIA',
                          value: hasSelectedDia ? jobDia : null,
                          options: jobDiaChoices,
                          onChanged: (value) {
                            if (jobDia == value) return;
                            update(() {
                              jobDia = value;
                              jobId = null;
                            });
                          },
                        ),
                  () => ref.invalidate(_jobProgramDiasProvider),
                ),
                if (hasSelectedDia && !jobProgramDias.hasError) ...[
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final status in _JobStatus.values)
                        ChoiceChip(
                          label: Text(status.label),
                          selected: jobStatus == status,
                          onSelected: (_) {
                            if (jobStatus == status) return;
                            update(() {
                              jobStatus = status;
                              jobId = null;
                            });
                          },
                        ),
                    ],
                  ),
                  loadView(
                    jobs,
                    (_) => jobChoices.isEmpty
                        ? Notice(
                            'No ${jobStatus.label.toLowerCase()} jobs for DIA $jobDia.',
                          )
                        : SearchPicker(
                            label: 'Select job number',
                            value: pickedJob == null ? null : jobId,
                            options: jobChoices,
                            onChanged: (value) => update(() => jobId = value),
                          ),
                    () => ref.invalidate(jobsProvider),
                  ),
                ],
                if (pickedJob != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('Party · ${pickedJob['party']}'),
                  ),
                const SizedBox(height: 16),
                Text(
                  'Report Display Options',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Show Day and Night Shift Breakdown'),
                  subtitle: const Text('Applies to the PDF.'),
                  value: showShiftBreakdown,
                  onChanged: (value) =>
                      update(() => showShiftBreakdown = value ?? false),
                ),
              ],
              if (range) const SizedBox(height: 16),
              if (!shiftReport)
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    icon: const Icon(Icons.summarize_outlined),
                    label: const Text('Generate Report'),
                    onPressed: !canGenerate
                        ? null
                        : () => setState(() {
                            request = ReportRequest(
                              kind: kind,
                              start: jobReport ? null : start,
                              end: range ? end : null,
                              jobs: {
                                if (jobReport) jobId!: jobChoices[jobId]!,
                                if (rangeByJob)
                                  for (final key in selected)
                                    key: jobChoices[key]!,
                              },
                              dias: useDias ? selected : const [],
                              showShiftBreakdown:
                                  jobReport && showShiftBreakdown,
                            );
                          }),
                  ),
                ),
            ],
          ),
        ),
        if (snapshot != null)
          loadView(
            snapshot,
            (data) => _ReportResult(data: data),
            () => ref.invalidate(provider!),
          ),
      ],
    );
  }
}

class _ReportSelectionsDialog extends StatefulWidget {
  const _ReportSelectionsDialog({
    required this.byDia,
    required this.options,
    required this.selected,
  });

  final bool byDia;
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
      title: Text(
        widget.byDia ? 'Select DIA identifiers' : 'Select job numbers',
      ),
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
            Wrap(
              children: [
                TextButton(
                  onPressed: () =>
                      setState(() => selected.addAll(widget.options.keys)),
                  child: Text(widget.byDia ? 'Select All DIA' : 'Select All'),
                ),
                TextButton(
                  onPressed: () => setState(selected.clear),
                  child: const Text('Clear Selection'),
                ),
              ],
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
        if (data.request.kind == ReportKind.job) ...[
          const SizedBox(height: 12),
          Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Job ${data.request.jobs.values.single}',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                for (final (label, value) in data.jobDetails(
                  data.request.jobs.keys.single,
                  data.period,
                ))
                  Text('$label · $value'),
              ],
            ),
          ),
        ],
        for (final section in data.sections) ...[
          const SizedBox(height: 12),
          _ReportTable(
            key: ValueKey(section.title),
            section: section,
            columns: data.columns,
            numericFrom: ReportData.identityHeaders.length + 2,
            showTotal:
                data.sections.length > 1 ||
                data.totalLabel != section.totalLabel,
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
    required this.showTotal,
  });
  final ReportSection section;
  final List<String> columns;
  final int numericFrom;
  final bool showTotal;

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
          if (widget.showTotal)
            Text(
              '${widget.section.totalLabel} · ${kg(widget.section.total)} kg',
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
