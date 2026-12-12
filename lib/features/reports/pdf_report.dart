import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/domain.dart';
import 'report_model.dart';

const _blue = PdfColor.fromInt(0xFF3568A8);
const _cream = PdfColor.fromInt(0xFFFFF8E7);
const _paleBlue = PdfColor.fromInt(0xFFEAF1FC);
const _tableHead = PdfColor.fromInt(0xFFF1F5F9);
const _ink = PdfColor.fromInt(0xFF1E293B);
const _muted = PdfColor.fromInt(0xFF64748B);
const _line = PdfColor.fromInt(0xFFDCE4EE);
const _green = PdfColor.fromInt(0xFF15803D);
const _amber = PdfColor.fromInt(0xFFA16207);

PdfPageFormat reportFormat(ReportRequest request) =>
    request.isShift ? PdfPageFormat.a4.landscape : PdfPageFormat.a4;

pw.Table _table({
  required List<List<String>> rows,
  required List<double> widths,
  List<String>? columns,
  int? numericFrom,
  bool summary = false,
}) => pw.Table(
  border: pw.TableBorder.all(color: _line, width: .5),
  columnWidths: {
    for (final (index, width) in widths.indexed)
      index: pw.FlexColumnWidth(width),
  },
  defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
  children: [
    if (columns != null)
      pw.TableRow(
        repeat: true,
        decoration: const pw.BoxDecoration(color: _tableHead),
        children: [
          for (final (index, column) in columns.indexed)
            _cell(
              column,
              bold: true,
              numeric: numericFrom != null && index >= numericFrom,
            ),
        ],
      ),
    for (final row in rows)
      pw.TableRow(
        decoration: const pw.BoxDecoration(color: PdfColors.white),
        children: [
          for (final (index, value) in row.indexed)
            _cell(
              value,
              bold: summary && index == 1,
              numeric:
                  (numericFrom != null && index >= numericFrom) ||
                  (summary && index == 1 && value.endsWith(' kg')),
              color: summary && index == 1
                  ? _summaryColor(row.first, value)
                  : _ink,
            ),
        ],
      ),
  ],
);

PdfColor _summaryColor(String label, String value) => switch (label) {
  'Completion Status' =>
    value == 'Completed'
        ? _green
        : value == 'Pending'
        ? _amber
        : _blue,
  'Accepted Production Shortage' => _amber,
  'Excess Production' => _blue,
  _ => _ink,
};

pw.Widget _cell(
  String value, {
  required bool bold,
  required bool numeric,
  PdfColor color = _ink,
}) => pw.Padding(
  padding: const pw.EdgeInsets.symmetric(horizontal: 7, vertical: 4),
  child: pw.Text(
    value,
    textAlign: numeric ? pw.TextAlign.right : pw.TextAlign.left,
    style: pw.TextStyle(
      fontSize: 9,
      color: color,
      fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
    ),
  ),
);

pw.Widget _band(String title) => pw.Container(
  width: double.infinity,
  color: _paleBlue,
  padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
  child: pw.Text(
    title,
    style: pw.TextStyle(
      color: _blue,
      fontSize: 11,
      fontWeight: pw.FontWeight.bold,
    ),
  ),
);

pw.Widget _total(ReportTotal total, {bool grand = false}) {
  final style = pw.TextStyle(
    color: grand ? PdfColors.white : _ink,
    fontWeight: pw.FontWeight.bold,
    fontSize: grand ? 11 : 9.5,
  );
  return pw.Container(
    color: grand ? _blue : _cream,
    padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    child: pw.Row(
      children: [
        pw.Expanded(child: pw.Text(total.$1, style: style)),
        pw.SizedBox(width: 8),
        pw.Text(
          '${kg(total.$2)} kg',
          textAlign: pw.TextAlign.right,
          style: style,
        ),
      ],
    ),
  );
}

List<pw.Widget> _sections(ReportData report) => [
  for (final section in report.sections) ...[
    pw.NewPage(freeSpace: section.info.isEmpty ? 80 : 210),
    pw.SizedBox(height: 10),
    _band(section.title),
    if (section.info.isNotEmpty) ...[
      _table(
        rows: [
          for (final field in section.info) [field.$1, field.$2],
        ],
        widths: const [1, 2],
      ),
      pw.SizedBox(height: 8),
    ],
    if (section.records.isEmpty)
      pw.Container(
        width: double.infinity,
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: _line, width: .5),
        ),
        child: _cell(
          'No Production',
          bold: false,
          numeric: false,
          color: _muted,
        ),
      )
    else
      _table(
        rows: section.records,
        columns: report.columns,
        widths: report.columnWeights,
        numericFrom: report.numericFrom,
      ),
    if (section.summary.isNotEmpty) ...[
      pw.NewPage(freeSpace: 55),
      pw.SizedBox(height: 8),
      _table(
        rows: [
          for (final field in section.summary) [field.$1, field.$2],
        ],
        columns: const ['Particulars', 'Details'],
        widths: const [2, 1],
        summary: true,
      ),
    ],
    if (section.reason case final reason?)
      pw.Padding(
        padding: const pw.EdgeInsets.only(top: 6),
        child: pw.Text(
          'Completion reason: $reason',
          style: const pw.TextStyle(fontSize: 9, color: _ink),
        ),
      ),
    for (final total in section.shiftTotals) _total(total),
    if (section.dailyTotal case final total?) _total(total),
  ],
  pw.SizedBox(height: 10),
  _total(report.grandTotal, grand: true),
];

Future<Uint8List> buildReportPdf(ReportData report) async {
  if (!report.canExport) {
    throw StateError('No report is available for the selected filters.');
  }
  final image = await rootBundle.load(logoAsset);
  final regular = await rootBundle.load('assets/fonts/roboto-regular.ttf');
  final bold = await rootBundle.load('assets/fonts/roboto-bold.ttf');
  final logo = pw.MemoryImage(
    image.buffer.asUint8List(image.offsetInBytes, image.lengthInBytes),
  );
  final doc = pw.Document(
    title: report.request.title,
    author: companyName,
    theme: pw.ThemeData.withFont(
      base: pw.Font.ttf(regular),
      bold: pw.Font.ttf(bold),
    ),
  );
  doc.addPage(
    pw.MultiPage(
      maxPages: report.recordCount + report.sections.length * 2 + 5,
      pageFormat: reportFormat(report.request),
      margin: const pw.EdgeInsets.all(32),
      header: (_) => pw.Container(
        margin: const pw.EdgeInsets.only(bottom: 8),
        padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        color: _blue,
        child: pw.Row(
          children: [
            pw.Image(logo, width: 34, height: 34, fit: pw.BoxFit.contain),
            pw.Expanded(
              child: pw.Column(
                children: [
                  pw.Text(
                    companyName.toUpperCase(),
                    style: pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 17,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.SizedBox(height: 3),
                  pw.Text(
                    report.request.kind.heading,
                    style: pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 10,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
            pw.SizedBox(width: 34),
          ],
        ),
      ),
      footer: (context) => pw.Column(
        children: [
          pw.Divider(color: _line, thickness: .5),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                companyName,
                style: const pw.TextStyle(fontSize: 8, color: _muted),
              ),
              pw.Text(
                'Page ${context.pageNumber} of ${context.pagesCount}',
                style: const pw.TextStyle(fontSize: 8, color: _muted),
              ),
            ],
          ),
        ],
      ),
      build: (_) => [
        pw.Container(
          width: double.infinity,
          color: _cream,
          padding: const pw.EdgeInsets.all(8),
          child: pw.Text(
            report.request.filters.join('   |   '),
            style: const pw.TextStyle(fontSize: 9, color: _ink),
          ),
        ),
        ..._sections(report),
      ],
    ),
  );
  return doc.save();
}
