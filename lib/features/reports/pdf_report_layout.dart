import '../../core/domain.dart';
import 'report_model.dart';

typedef PdfReportTotal = (String, int);

typedef PdfReportTable = ({
  String title,
  List<List<String>> records,
  PdfReportTotal total,
});

typedef PdfReportSection = ({
  String? title,
  List<(String, String)> details,
  List<PdfReportTable> tables,
  PdfReportTotal? total,
});

class PdfReportLayout {
  PdfReportLayout(this.report);

  final ReportData report;
  ReportRequest get request => report.request;
  bool get _shiftReport => request.kind == ReportKind.shift;

  List<String> get _shiftHeaders => [
    if (request.showDay) 'Day Shift Production (kg)',
    if (request.showNight) 'Night Shift Production (kg)',
    if (request.shift == null) 'Total Production (kg)',
  ];

  late final List<String> columns = [
    'Date',
    if (request.byDia) ...['Job Number', 'Party Name'],
    'Design',
    if (_shiftReport)
      ..._shiftHeaders
    else ...[
      'Production Quantity (kg)',
      'Cumulative Production (kg)',
    ],
    if (request.byDia) 'Daily Total (kg)' else 'Remaining Balance (kg)',
  ];

  int get numericFrom => request.byDia ? 4 : 2;
  bool get landscape => request.byDia || columns.length > 5;

  late final List<PdfReportSection> sections = request.byDia
      ? [
          (
            title: null,
            details: const [],
            tables: report.diaSections.map(_dailyTable).toList(),
            total: null,
          ),
        ]
      : [
          for (final job in report.jobs)
            (
              title: 'Job ${job.number}',
              details: job.details(includeBalance: !_shiftReport),
              tables: job.sections.map(_jobDiaTable).toList(),
              total: request.kind == ReportKind.party
                  ? ('Job ${job.number} Production Total', job.total)
                  : null,
            ),
        ];

  int get recordCount => sections.fold(
    0,
    (sum, section) =>
        sum +
        section.tables.fold(0, (count, table) => count + table.records.length),
  );

  List<String> _shiftCells(int day, int night) => [
    if (request.showDay) kg(day),
    if (request.showNight) kg(night),
    if (request.shift == null) kg(day + night),
  ];

  String _design(ReportProgram program) =>
      '${program.design}\n${program.label} · Loop ${program.loop} · ${kg(program.ordered)} kg ordered';

  PdfReportTable _jobDiaTable(ReportSection section) {
    final recorded = <String>{};
    return (
      title: section.designs.length == 1
          ? '${section.title} - ${section.designs.single}'
          : section.title,
      records: [
        for (final line in section.lines)
          [
            dbDateLabel(line.date),
            recorded.add(line.program.id)
                ? _design(line.program)
                : '${line.program.design} · ${line.program.label}',
            if (_shiftReport)
              ..._shiftCells(line.day, line.night)
            else ...[
              kg(line.quantity),
              kg(line.cumulative),
            ],
            kg(line.balance),
          ],
        for (final program in section.programs)
          if (!recorded.contains(program.id))
            [
              'No production',
              _design(program),
              '0',
              kg(program.produced),
              kg(program.balance),
            ],
      ],
      total: ('${section.title} Production Total', section.total),
    );
  }

  PdfReportTable _dailyTable(ReportSection section) {
    final byDate = <String, List<ReportLine>>{};
    for (final line in section.lines) {
      (byDate[line.date] ??= []).add(line);
    }

    final records = <List<String>>[];
    final end = request.end!;
    for (
      var date = request.start!;
      !date.isAfter(end);
      date = DateTime(date.year, date.month, date.day + 1)
    ) {
      final lines = byDate[isoDate(date)];
      if (lines == null) {
        records.add([
          prettyDate(date),
          '',
          '',
          'No production',
          ..._shiftCells(0, 0),
          '0',
        ]);
        continue;
      }
      final daily = lines.fold(0, (sum, line) => sum + line.quantity);
      for (final (index, line) in lines.indexed) {
        records.add([
          index == 0 ? prettyDate(date) : '',
          line.jobNumber,
          line.party,
          '${line.program.design}\n${line.program.label}',
          ..._shiftCells(line.day, line.night),
          index == 0 ? kg(daily) : '',
        ]);
      }
    }
    return (
      title: section.title,
      records: records,
      total: ('${section.title} Production Total', section.total),
    );
  }
}
