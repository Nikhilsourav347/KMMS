import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/domain.dart';
import 'pdf_report_layout.dart';
import 'report_model.dart';

const _blue = PdfColor.fromInt(0xFF3568A8);
const _darkBlue = PdfColor.fromInt(0xFF244A7B);
const _cream = PdfColor.fromInt(0xFFFFF8E7);
const _ink = PdfColor.fromInt(0xFF202731);
const _line = PdfColor.fromInt(0xFFDBD1BF);
const _body = pw.TextStyle(fontSize: 8.5, color: _ink);
final _title = pw.TextStyle(
  fontSize: 13,
  fontWeight: pw.FontWeight.bold,
  color: _darkBlue,
);
final _columnTitle = pw.TextStyle(
  fontSize: 8,
  fontWeight: pw.FontWeight.bold,
  color: PdfColors.white,
);
final _detailLabel = pw.TextStyle(
  fontSize: 8,
  fontWeight: pw.FontWeight.bold,
  color: _darkBlue,
);
const _detailValue = pw.TextStyle(fontSize: 9.5, color: _ink);

final reportFormat = PdfPageFormat.a4.landscape;

pw.Table _table(
  List<String> headers,
  Iterable<List<String>> data, {
  required int numericFrom,
}) {
  pw.TableRow row(List<String> cells, int index, {bool header = false}) =>
      pw.TableRow(
        repeat: header,
        decoration: pw.BoxDecoration(
          color: header
              ? _blue
              : index.isOdd
              ? _cream
              : PdfColors.white,
        ),
        children: [
          for (final (i, cell) in cells.indexed)
            pw.Container(
              alignment: i >= numericFrom
                  ? pw.Alignment.centerRight
                  : pw.Alignment.centerLeft,
              padding: pw.EdgeInsets.symmetric(
                horizontal: 5,
                vertical: header ? 4 : 3,
              ),
              child: pw.Text(
                cell,
                style: header ? _columnTitle : _body,
                textAlign: i >= numericFrom
                    ? pw.TextAlign.right
                    : pw.TextAlign.left,
              ),
            ),
        ],
      );

  return pw.Table(
    children: [
      row(headers, 0, header: true),
      for (final (i, cells) in data.indexed) row(cells, i),
    ],
    border: const pw.TableBorder(
      horizontalInside: pw.BorderSide(color: _line, width: .35),
      bottom: pw.BorderSide(color: _line, width: .5),
    ),
    columnWidths: {
      for (final (i, heading) in headers.indexed)
        i: pw.FlexColumnWidth(switch (heading) {
          'Date' => 1.1,
          'Party Name' => 1.45,
          'Design' => 1.85,
          'DIA' || 'Program' => .72,
          _ => 1.0,
        }),
    },
  );
}

pw.Widget _heading(String value) => pw.Padding(
  padding: const pw.EdgeInsets.only(top: 12, bottom: 6),
  child: pw.Text(value, style: _title),
);

pw.Table _jobDetailsBox(List<(String, String)> details) {
  pw.Widget cell((String, String) detail) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    child: pw.Column(
      mainAxisSize: pw.MainAxisSize.min,
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(detail.$1, style: _detailLabel),
        pw.SizedBox(height: 1),
        pw.Text(detail.$2, style: _detailValue),
      ],
    ),
  );

  const border = pw.BorderSide(color: _line, width: .55);
  return pw.Table(
    columnWidths: const {0: pw.FlexColumnWidth(), 1: pw.FlexColumnWidth()},
    border: const pw.TableBorder(
      top: border,
      bottom: border,
      left: border,
      right: border,
      horizontalInside: border,
      verticalInside: border,
    ),
    children: [
      for (var i = 0; i < details.length; i += 2)
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: _cream),
          children: [
            cell(details[i]),
            if (i + 1 < details.length) cell(details[i + 1]) else pw.SizedBox(),
          ],
        ),
    ],
  );
}

pw.Widget _totals(List<PdfReportTotal> totals) => pw.Container(
  padding: const pw.EdgeInsets.all(9),
  decoration: const pw.BoxDecoration(color: _blue),
  child: pw.Column(
    mainAxisSize: pw.MainAxisSize.min,
    children: [
      for (final (label, amount) in totals)
        pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 2),
          child: pw.Row(
            children: [
              pw.Expanded(child: pw.Text(label, style: _columnTitle)),
              pw.Text('${kg(amount)} kg', style: _columnTitle),
            ],
          ),
        ),
    ],
  ),
);

List<pw.Widget> _reportSections(PdfReportLayout layout) => [
  for (final section in layout.sections) ...[
    if (section.title case final title?) ...[
      pw.NewPage(freeSpace: 120),
      _heading(title),
    ],
    if (section.details.isNotEmpty) _jobDetailsBox(section.details),
    for (final table in section.tables) ...[
      if (table.title case final title?) ...[
        pw.NewPage(freeSpace: 86),
        _heading(title),
      ],
      _table(layout.columns, table.records, numericFrom: layout.numericFrom),
      if (table.records.isEmpty)
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 6),
          child: pw.Text('No production in the selected period.', style: _body),
        ),
      if (table.totals.isNotEmpty) ...[
        pw.NewPage(freeSpace: 35),
        pw.SizedBox(height: 5),
        for (final (label, amount) in table.totals)
          pw.Text('$label · ${kg(amount)} kg', style: _body),
      ],
    ],
    if (section.totals.isNotEmpty) ...[
      pw.SizedBox(height: 8),
      _totals(section.totals),
    ],
  ],
  if (layout.totals.isNotEmpty) ...[
    pw.SizedBox(height: 8),
    _totals(layout.totals),
  ],
];

Future<Uint8List> buildReportPdf(ReportData report) async {
  final request = report.request;
  if (!report.canExport) {
    throw StateError('No production records found for the selected filters.');
  }
  final layout = PdfReportLayout(report);
  final image = await rootBundle.load(logoAsset);
  final regular = await rootBundle.load('assets/fonts/roboto-regular.ttf');
  final strong = await rootBundle.load('assets/fonts/roboto-bold.ttf');
  final logo = pw.MemoryImage(
    image.buffer.asUint8List(image.offsetInBytes, image.lengthInBytes),
  );
  final doc = pw.Document(
    title: request.title,
    author: companyName,
    subject: report.reference,
    theme: pw.ThemeData.withFont(
      base: pw.Font.ttf(regular),
      bold: pw.Font.ttf(strong),
    ),
  );
  doc.addPage(
    pw.MultiPage(
      // A data-derived ceiling guards against a layout error in debug builds.
      maxPages:
          layout.recordCount * 2 +
          layout.sections.fold(
            8,
            (sum, section) =>
                sum + section.details.length + section.tables.length * 3,
          ),
      pageFormat: reportFormat,
      margin: const pw.EdgeInsets.fromLTRB(34, 28, 34, 28),
      header: (_) => pw.Container(
        margin: const pw.EdgeInsets.only(bottom: 12),
        padding: const pw.EdgeInsets.all(11),
        decoration: const pw.BoxDecoration(color: _blue),
        child: pw.Row(
          children: [
            pw.Image(logo, width: 43, height: 43, fit: pw.BoxFit.contain),
            pw.SizedBox(width: 11),
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    companyName.toUpperCase(),
                    style: pw.TextStyle(
                      color: _cream,
                      fontSize: 18,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(
                    request.title,
                    style: const pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      footer: (context) => pw.Column(
        children: [
          pw.Divider(color: _line, thickness: .5),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(companyName, style: _body),
              pw.Text(
                'Page ${context.pageNumber} of ${context.pagesCount}',
                style: _body,
              ),
            ],
          ),
        ],
      ),
      build: (_) => [
        for (final filter in request.filterLines)
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 4),
            child: pw.Text(filter, style: _body),
          ),
        pw.Text(
          'Generated ${dbTimeLabel(report.generated.toIso8601String())}  |  ${report.reference}',
          style: _body,
        ),
        pw.SizedBox(height: 10),
        ..._reportSections(layout),
      ],
    ),
  );
  return doc.save();
}
