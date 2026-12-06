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

  List<String> get _shiftHeaders => [
    if (request.showDay) 'Day Shift Production (kg)',
    if (request.showNight) 'Night Shift Production (kg)',
    if (request.shift == null) 'Total Production (kg)',
  ];

  late final List<String> columns = request.isShift
      ? [
          if (request.isRange) 'Date',
          'Job Number',
          'Party Name',
          'Design',
          ..._shiftHeaders,
          if (request.isRange) 'Daily Total (kg)',
        ]
      : const [
          'Date',
          'Design',
          'Production Quantity (kg)',
          'Cumulative Production (kg)',
          'Remaining Balance (kg)',
        ];

  int get numericFrom => columns.indexOf('Design') + 1;
  bool get landscape => request.isShift;

  late final List<PdfReportSection> sections = request.isShift
      ? [
          (
            title: null,
            details: const [],
            tables: report.diaSections.map(_shiftTable).toList(),
            total: null,
          ),
        ]
      : [
          for (final job in report.jobs)
            (
              title: 'Job ${job.number}',
              details: job.details(),
              tables: job.sections.map(_jobDiaTable).toList(),
              total: ('Job ${job.number} Production Total', job.total),
            ),
        ];

  int get recordCount => sections.fold(
    0,
    (sum, section) =>
        sum +
        section.tables.fold(0, (count, table) => count + table.records.length),
  );

  List<PdfReportTotal> get shiftTotals => [
    if (request.isShift && request.showDay)
      ('Total Day Shift Production', report.shiftTotals.day),
    if (request.isShift && request.showNight)
      ('Total Night Shift Production', report.shiftTotals.night),
  ];

  List<String> _shiftCells(int day, int night) => [
    if (request.showDay) kg(day),
    if (request.showNight) kg(night),
    if (request.shift == null) kg(day + night),
  ];

  String _design(ReportProgram program) =>
      '${program.design}\n${program.label} · Loop Length ${program.loop} · ${kg(program.ordered)} kg ordered';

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
            kg(line.quantity),
            kg(line.cumulative),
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

  List<String> _shiftRow(ReportLine line) => [
    line.jobNumber,
    line.party,
    '${line.program.design}\n${line.program.label}',
    ..._shiftCells(line.day, line.night),
  ];

  PdfReportTable _shiftTable(ReportSection section) => (
    title: section.title,
    records: request.isRange
        ? _rangeRecords(section.lines)
        : section.lines.map(_shiftRow).toList(),
    total: ('${section.title} Production Total', section.total),
  );

  List<List<String>> _rangeRecords(List<ReportLine> production) {
    final byDate = <String, List<ReportLine>>{};
    for (final line in production) {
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
          ..._shiftRow(line),
          index == 0 ? kg(daily) : '',
        ]);
      }
    }
    return records;
  }
}
