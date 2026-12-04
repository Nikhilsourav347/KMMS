import '../../core/domain.dart';
import 'report_model.dart';

typedef PdfReportTotal = (String, int);

typedef PdfReportTable = ({
  String? title,
  List<List<String>> records,
  List<PdfReportTotal> totals,
});

typedef PdfReportSection = ({
  String? title,
  List<(String, String)> details,
  List<PdfReportTable> tables,
  List<PdfReportTotal> totals,
});

class PdfReportLayout {
  PdfReportLayout(this.report);

  final ReportData report;
  ReportRequest get request => report.request;
  bool get _shiftReport => request.kind == ReportKind.shift;
  bool get _split =>
      request.showShiftBreakdown || (_shiftReport && request.shift == null);

  late final List<String> columns = request.byDia
      ? [
          'Date',
          'Job Number',
          'Party Name',
          'DIA',
          'Design',
          'Production Quantity (kg)',
          'Daily Total (kg)',
        ]
      : [
          ...ReportData.identityHeaders.skip(_shiftReport ? 1 : 0),
          if (_split) ...[
            'Day Shift Production (kg)',
            'Night Shift Production (kg)',
            'Total Production (kg)',
          ] else if (_shiftReport)
            '${request.shift!.label} Shift Production (kg)'
          else
            'Production Quantity (kg)',
          if (!_shiftReport) 'Cumulative Production (kg)',
          'Remaining Balance (kg)',
        ];

  int get numericFrom => request.byDia || _shiftReport
      ? ReportData.identityHeaders.length - 1
      : ReportData.identityHeaders.length;

  late final List<PdfReportSection> sections = _sections();

  late final int recordCount = sections.fold(
    0,
    (sum, section) =>
        sum +
        section.tables.fold(0, (count, table) => count + table.records.length),
  );

  List<PdfReportTotal> get totals {
    if (_shiftReport && request.shift == null) {
      return [
        (
          'Total Day Shift Production',
          report.production.fold(0, (sum, line) => sum + line.day),
        ),
        (
          'Total Night Shift Production',
          report.production.fold(0, (sum, line) => sum + line.night),
        ),
        ('Overall Production', report.period),
      ];
    }
    return [
      if (_shiftReport) ...[
        (report.totalLabel, report.period),
        ('Overall Production', report.period),
      ],
      if (request.kind == ReportKind.range)
        ('Grand Total Production', report.period),
    ];
  }

  List<PdfReportSection> _sections() {
    if (request.byDia) {
      return [
        (
          title: null,
          details: const [],
          tables: [for (final dia in report.dias) _dailyTable(dia)],
          totals: const [],
        ),
      ];
    }
    if (_shiftReport) {
      return [
        (
          title: null,
          details: const [],
          tables: [
            (
              title: null,
              records: report.production.map(_productionCells).toList(),
              totals: const [],
            ),
          ],
          totals: const [],
        ),
      ];
    }
    return [
      for (final job in report.jobs.entries) _jobSection(job.key, job.value),
    ];
  }

  PdfReportSection _jobSection(String id, String number) {
    final programs = report.jobPrograms(id).toList();
    final lines = report.jobProduction(id).toList();
    final total = lines.fold(0, (sum, line) => sum + line.quantity);
    final dias = report.jobDias(id);

    // The program numbers keep each design paired with its own loop length.
    final programGroups = <String, Map<(String, String), List<String>>>{};
    for (final p in programs) {
      final groups = programGroups[cellText(p['dia'])] ??= {};
      final key = (cellText(p['specification']), cellText(p['loop_length']));
      (groups[key] ??= []).add(
        cellText(p['position'] ?? p['program_position']),
      );
    }
    return (
      title: 'Job $number',
      details: [
        for (final (label, value) in report.jobDetails(
          id,
          total,
          includeProductionTotals: false,
        ))
          if (!const {'Design', 'Loop Length'}.contains(label)) (label, value),
        for (final dia in dias)
          for (final MapEntry(key: (design, loop), value: positions)
              in programGroups[dia]?.entries ?? const [])
            (
              'DIA $dia · Program ${positions.join(', ')}',
              '$design · Loop Length $loop',
            ),
      ],
      tables: [for (final dia in dias) _jobDiaTable(dia, programs, lines)],
      totals: [
        if (request.kind == ReportKind.job) ...[
          (
            'Total Ordered Quantity',
            programs.fold(0, (sum, p) => sum + grams(p['ordered_kg'])),
          ),
          (
            request.end == null
                ? 'Total Produced Quantity'
                : 'Production in selected period',
            total,
          ),
          (
            'Remaining Job Balance',
            programs.fold(0, (sum, p) => sum + grams(p['balance_kg'])),
          ),
        ] else
          ('Job $number Period Production', total),
      ],
    );
  }

  PdfReportTable _jobDiaTable(
    String dia,
    List<RowData> programs,
    List<ReportLine> lines,
  ) {
    final matching = lines.where((line) => line.dia == dia).toList();
    final balance = programs
        .where((program) => cellText(program['dia']) == dia)
        .fold(0, (sum, program) => sum + grams(program['balance_kg']));
    return (
      title: 'DIA $dia',
      records: matching.map(_productionCells).toList(),
      totals: [
        (
          'DIA $dia Production Total',
          matching.fold(0, (sum, line) => sum + line.quantity),
        ),
        (
          request.end == null
              ? 'DIA $dia Remaining Balance'
              : 'DIA $dia Balance as of ${prettyDate(request.end!)}',
          balance,
        ),
      ],
    );
  }

  List<String> _productionCells(ReportLine line) => [
    ...line.identityCells.skip(_shiftReport ? 1 : 0),
    if (_split) ...[kg(line.day), kg(line.night)],
    kg(line.quantity),
    if (!_shiftReport) kg(line.cumulative),
    kg(line.balance),
  ];

  PdfReportTable _dailyTable(String dia) {
    final byDate = <String, List<ReportLine>>{};
    for (final line in report.production.where((line) => line.dia == dia)) {
      (byDate[line.date] ??= []).add(line);
    }

    var total = 0;
    final records = <List<String>>[];
    final end = plainDate(request.end!);
    for (
      var date = plainDate(request.start!);
      !date.isAfter(end);
      date = DateTime(date.year, date.month, date.day + 1)
    ) {
      final lines = byDate[isoDate(date)];
      if (lines == null) {
        records.add([prettyDate(date), 'No Production', '', dia, '', '0', '0']);
        continue;
      }
      final daily = lines.fold(0, (sum, line) => sum + line.quantity);
      total += daily;
      // The PDF table has no vertical spans. Leave subsequent date and total cells blank.
      for (final (index, line) in lines.indexed) {
        records.add([
          if (index == 0) prettyDate(date) else '',
          cellText(line.data['job_number']),
          cellText(line.data['party']),
          dia,
          cellText(line.data['specification']),
          kg(line.quantity),
          if (index == 0) kg(daily) else '',
        ]);
      }
    }
    return (
      title: 'DIA $dia',
      records: records,
      totals: [('DIA $dia Production Total', total)],
    );
  }
}
