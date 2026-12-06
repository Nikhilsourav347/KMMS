import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/domain.dart';
import 'pdf_report_layout.dart';
import 'report_model.dart';

const _blue = PdfColor.fromInt(0xFF3568A8);
const _cream = PdfColor.fromInt(0xFFFFF8E7);
const _paleBlue = PdfColor.fromInt(0xFFEAF1FC);
const _stripe = PdfColor.fromInt(0xFFF8FAFC);
const _ink = PdfColor.fromInt(0xFF1E293B);
const _muted = PdfColor.fromInt(0xFF64748B);
const _line = PdfColor.fromInt(0xFFE2E8F0);
const _body = pw.TextStyle(fontSize: 9.5, color: _ink);
final _heading = pw.TextStyle(
  fontSize: 13,
  fontWeight: pw.FontWeight.bold,
  color: _ink,
);
final _columnTitle = pw.TextStyle(
  fontSize: 9,
  fontWeight: pw.FontWeight.bold,
  color: _ink,
);
const _detailLabel = pw.TextStyle(fontSize: 8, color: _muted);

PdfPageFormat reportFormat(ReportRequest request) =>
    request.isShift ? PdfPageFormat.a4.landscape : PdfPageFormat.a4;

pw.Table _table(PdfReportLayout layout, List<List<String>> records) {
  final headers = layout.columns;
  pw.TableRow row(List<String> cells, int index, {bool header = false}) =>
      pw.TableRow(
        repeat: header,
        decoration: pw.BoxDecoration(
          color: header
              ? _paleBlue
              : index.isOdd
              ? _stripe
              : PdfColors.white,
        ),
        children: [
          for (final (i, cell) in cells.indexed)
            pw.Container(
              alignment: i >= layout.numericFrom
                  ? pw.Alignment.centerRight
                  : pw.Alignment.centerLeft,
              padding: const pw.EdgeInsets.symmetric(
                horizontal: 7,
                vertical: 6,
              ),
              child: pw.Text(
                cell,
                style: header ? _columnTitle : _body,
                textAlign: i >= layout.numericFrom
                    ? pw.TextAlign.right
                    : pw.TextAlign.left,
              ),
            ),
        ],
      );

  return pw.Table(
    children: [
      row(headers, 0, header: true),
      for (final (i, cells) in records.indexed) row(cells, i),
    ],
    border: const pw.TableBorder(
      horizontalInside: pw.BorderSide(color: _line, width: .45),
      bottom: pw.BorderSide(color: _line, width: .5),
    ),
    columnWidths: {
      for (final (i, heading) in headers.indexed)
        i: pw.FlexColumnWidth(switch (heading) {
          'Date' => 1.02,
          'Job Number' => .96,
          'Party Name' => 1.4,
          'Design' => layout.landscape ? 1.65 : 2.3,
          _ => 1.0,
        }),
    },
  );
}

pw.Table _jobDetails(List<(String, String)> details, int columns) {
  pw.Widget cell((String, String) detail) => pw.Padding(
    padding: const pw.EdgeInsets.symmetric(horizontal: 9, vertical: 5),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(detail.$1, style: _detailLabel),
        pw.SizedBox(height: 2),
        pw.Text(detail.$2, style: _columnTitle),
      ],
    ),
  );

  return pw.Table(
    columnWidths: {
      for (var i = 0; i < columns; i++) i: const pw.FlexColumnWidth(),
    },
    children: [
      for (var i = 0; i < details.length; i += columns)
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: _cream),
          children: [
            for (var j = 0; j < columns; j++)
              if (i + j < details.length)
                cell(details[i + j])
              else
                pw.SizedBox(),
          ],
        ),
    ],
  );
}

pw.Widget _band(String title) => pw.Container(
  padding: const pw.EdgeInsets.symmetric(horizontal: 9, vertical: 7),
  color: _blue,
  child: pw.Row(
    children: [
      pw.Expanded(
        child: pw.Text(
          title,
          style: pw.TextStyle(
            fontSize: 11,
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.white,
          ),
        ),
      ),
    ],
  ),
);

pw.Widget _total(PdfReportTotal total, {bool grand = false}) => pw.Container(
  padding: pw.EdgeInsets.symmetric(horizontal: 9, vertical: grand ? 12 : 7),
  color: grand ? _blue : _cream,
  child: pw.Row(
    children: [
      pw.Expanded(
        child: pw.Text(
          total.$1,
          style: pw.TextStyle(
            fontWeight: pw.FontWeight.bold,
            fontSize: grand ? 11 : 9.5,
            color: grand ? PdfColors.white : _ink,
          ),
        ),
      ),
      pw.SizedBox(width: 8),
      pw.Text(
        '${NumberFormat('#,##0.###', 'en_US').format(total.$2 / 1000)} kg',
        style: pw.TextStyle(
          fontWeight: pw.FontWeight.bold,
          fontSize: grand ? 16 : 9.5,
          color: grand ? PdfColors.white : _ink,
        ),
      ),
    ],
  ),
);

List<pw.Widget> _reportSections(PdfReportLayout layout) => [
  for (final section in layout.sections) ...[
    if (section.title case final title?) ...[
      pw.NewPage(freeSpace: layout.landscape ? 192 : 224),
      pw.Padding(
        padding: const pw.EdgeInsets.only(top: 8, bottom: 6),
        child: pw.Text(title, style: _heading),
      ),
      _jobDetails(section.details, layout.landscape ? 3 : 2),
    ],
    for (final table in section.tables) ...[
      // Reserve space for the band, header and a wrapped first data row.
      pw.NewPage(freeSpace: 98),
      pw.SizedBox(height: 8),
      _band(table.title),
      _table(layout, table.records),
      _total(table.total),
    ],
    if (section.total case final total?) ...[
      pw.SizedBox(height: 5),
      _total(total),
    ],
  ],
  pw.SizedBox(height: 10),
  pw.Container(
    child: pw.Column(
      mainAxisSize: pw.MainAxisSize.min,
      children: [
        if (layout.shiftTotals.isNotEmpty)
          pw.Row(
            children: [
              for (final total in layout.shiftTotals)
                pw.Expanded(child: _total(total)),
            ],
          ),
        _total(('GRAND TOTAL PRODUCTION', layout.report.period), grand: true),
      ],
    ),
  ),
];

Future<Uint8List> buildReportPdf(ReportData report) async {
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
  final generatedDate = prettyDate(indiaTime(report.generated));
  final doc = pw.Document(
    title: report.request.title,
    author: companyName,
    theme: pw.ThemeData.withFont(
      base: pw.Font.ttf(regular),
      bold: pw.Font.ttf(strong),
    ),
  );
  doc.addPage(
    pw.MultiPage(
      maxPages:
          layout.recordCount +
          layout.sections.fold(
            8,
            (sum, section) => sum + section.tables.length * 3,
          ),
      pageFormat: reportFormat(report.request),
      margin: const pw.EdgeInsets.all(32),
      header: (context) => pw.Container(
        margin: const pw.EdgeInsets.only(bottom: 12),
        padding: pw.EdgeInsets.symmetric(
          horizontal: 16,
          vertical: context.pageNumber == 1 ? 16 : 8,
        ),
        color: _blue,
        child: pw.Row(
          children: [
            pw.Image(
              logo,
              width: context.pageNumber == 1 ? 46 : 34,
              height: context.pageNumber == 1 ? 46 : 34,
              fit: pw.BoxFit.contain,
            ),
            pw.SizedBox(width: 13),
            pw.Expanded(
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Text(
                    companyName.toUpperCase(),
                    style: pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 21,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.SizedBox(height: 3),
                  pw.Text(
                    report.request.isShift
                        ? report.request.title
                        : '${report.request.title} · ${report.request.jobDateLabel}',
                    style: pw.TextStyle(
                      color: PdfColors.white,
                      fontSize: 12,
                      fontWeight: pw.FontWeight.bold,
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
              pw.Text(companyName, style: _detailLabel),
              pw.Text('Generated $generatedDate (IST)', style: _detailLabel),
              pw.Text(
                'Page ${context.pageNumber} of ${context.pagesCount}',
                style: _detailLabel,
              ),
            ],
          ),
        ],
      ),
      build: (_) => [
        pw.Text('Report date · $generatedDate (IST)', style: _columnTitle),
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 4),
          child: pw.Text(
            report.request.filterLines(includeJobDate: false).join('  |  '),
            style: _body,
          ),
        ),
        pw.SizedBox(height: 7),
        ..._reportSections(layout),
      ],
    ),
  );
  return doc.save();
}
