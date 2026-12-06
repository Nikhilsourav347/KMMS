import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/features/reports/pdf_report.dart';
import 'package:ukm/features/reports/pdf_report_layout.dart';
import 'package:ukm/features/reports/report_model.dart';

const _party = 'Sundaram Textiles & Industrial Knitting Partners';
const _longDesign =
    'Long repeat single jersey with a reinforced diagonal weave and a contrasting edge stitch';
const _jobs = <RowData>[
  {
    'id': 'job-1',
    'job_number': 'QA-001',
    'job_date': '2026-10-18',
    'party': _party,
    'yarn': '60s dyed cotton and recycled polyester blend',
    'completed': true,
  },
  {
    'id': 'job-2',
    'job_number': 'QA-002',
    'job_date': '2026-10-23',
    'party': _party,
    'yarn': 'Combed cotton',
    'completed': false,
  },
];

RowData _program(
  String id,
  String job,
  int position,
  String dia,
  String design, {
  Object produced = '15.375',
}) => {
  'id': id,
  'job_id': job,
  'position': position,
  'dia': dia,
  'specification': design,
  'ordered_kg': '50.000',
  'produced_kg': produced,
  'loop_length': '2.80',
};

RowData _day(String program, String date, {Object cumulative = '15.375'}) => {
  'program_id': program,
  'production_date': date,
  'morning_kg': '2.125',
  'night_kg': '3.250',
  'cumulative_kg': cumulative,
};

const _registry = [
  {'dia': '28', 'type': 'Single Rib'},
  {'dia': '30', 'type': 'Single Jersey'},
  {'dia': '28A RIB'},
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final date = DateTime(2026, 11, 25);
  final end = DateTime(2026, 11, 27);

  ReportData report(
    ReportRequest request,
    List<RowData> programs,
    List<RowData> days,
  ) => ReportData(
    request,
    {'jobs': _jobs, 'programs': programs, 'days': days},
    generated: DateTime.utc(2026, 11, 28, 6),
    machines: _registry,
  );

  final programs = [
    _program('pr-1', 'job-1', 1, '28', _longDesign),
    _program('pr-2', 'job-1', 2, '28', 'Loop knit', produced: 50),
    _program('pr-3', 'job-1', 3, '30', 'Single Rib Design'),
    _program('pr-4', 'job-2', 1, '28', 'Airtex'),
    _program('pr-5', 'job-2', 2, '28A RIB', 'Derby rib'),
  ];
  final days = [
    _day('pr-1', '2026-11-25'),
    _day('pr-2', '2026-11-25', cumulative: 50),
    _day('pr-3', '2026-11-27'),
    _day('pr-4', '2026-11-25'),
    _day('pr-5', '2026-11-27'),
  ];

  Future<void> checkPdf(ReportData data, String name) async {
    final bytes = await buildReportPdf(data);
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    expect(bytes.length, greaterThan(10000));
    final directory = Platform.environment['UKM_PDF_QA_DIR'];
    if (directory != null) {
      await Directory(directory).create(recursive: true);
      await File('$directory/$name.pdf').writeAsBytes(bytes);
    }
  }

  test(
    'job date and DIA preserve separate programs and historical balances',
    () async {
      final data = report(
        ReportRequest(
          kind: ReportKind.job,
          start: date,
          end: date,
          jobNumber: 'QA-001',
          dia: '28',
        ),
        programs.take(2).toList(),
        days.take(2).toList(),
      );
      final layout = PdfReportLayout(data);
      expect(layout.columns, [
        'Date',
        'Design',
        'Production Quantity (kg)',
        'Cumulative Production (kg)',
        'Remaining Balance (kg)',
      ]);
      final section = layout.sections.single;
      final records = section.tables.single.records;
      expect(section.tables.single.title, 'DIA 28');
      expect(records[0][1], contains('Program 1'));
      expect(records[1][1], contains('Program 2'));
      expect(records.map((row) => row.skip(2).toList()), [
        ['5.375', '15.375', '34.625'],
        ['5.375', '50', '0'],
      ]);
      expect(section.tables.single.total.$2, 10750);
      expect(data.period, 10750);
      expect(
        data.jobs.single.details(screen: true),
        contains(('Current Job Status', 'Completed')),
      );
      expect(layout.landscape, isFalse);
      await checkPdf(data, 'job');
    },
  );

  test(
    'party history exports job and DIA totals with chronological multipage rows',
    () async {
      final manyDays = [
        for (var i = 38; i >= 0; i--)
          _day(
            'pr-1',
            isoDate(DateTime(2026, 10, 19 + i)),
            cumulative: '65.375',
          ),
        ...days.skip(1),
      ];
      final data = report(
        const ReportRequest(
          kind: ReportKind.party,
          partyId: 'party',
          partyName: _party,
        ),
        programs,
        manyDays,
      );
      final layout = PdfReportLayout(data);
      expect(layout.recordCount, 43);
      expect(layout.sections.map((section) => section.title), [
        'Job QA-001',
        'Job QA-002',
      ]);
      expect(layout.sections.first.tables.map((table) => table.title), [
        'DIA 30 - Single Rib Design',
        'DIA 28',
      ]);
      final history = layout.sections.first.tables.last.records;
      expect(history.first.first, '19 Oct 2026');
      expect(history.last.first, '26 Nov 2026');
      expect(layout.sections.first.total!.$2, 41 * 5375);
      expect(layout.sections.last.total!.$2, 2 * 5375);
      await checkPdf(data, 'party-multipage');
    },
  );

  for (final shift in [Shift.morning, Shift.night, null]) {
    test(
      'shift ${shift?.label ?? 'Both'} has the correct job and DIA table columns',
      () async {
        final scoped = [
          for (final row in days)
            {
              ...row,
              if (shift == Shift.morning)
                'cumulative_kg': grams(row['cumulative_kg']) / 1000 - 3.25,
            },
        ];
        for (final byDia in [false, true]) {
          final data = report(
            ReportRequest(
              kind: ReportKind.shift,
              start: date,
              end: end,
              shift: shift,
              isRange: true,
              byDia: byDia,
            ),
            programs,
            scoped,
          );
          final layout = PdfReportLayout(data);
          expect(layout.columns, [
            'Date',
            if (byDia) ...['Job Number', 'Party Name'],
            'Design',
            if (shift != Shift.night) 'Day Shift Production (kg)',
            if (shift != Shift.morning) 'Night Shift Production (kg)',
            if (shift == null) 'Total Production (kg)',
            byDia ? 'Daily Total (kg)' : 'Remaining Balance (kg)',
          ]);
          final output = shift == Shift.morning
              ? 2125
              : shift == Shift.night
              ? 3250
              : 5375;
          expect(data.period, 5 * output);
          if (byDia) {
            expect(layout.sections.single.tables.map((table) => table.title), [
              'DIA 30',
              'DIA 28',
              'DIA 28A RIB',
            ]);
            final table = layout.sections.single.tables[1];
            expect(table.records.map((row) => row.last), [
              kg(3 * output),
              '',
              '',
              '0',
              '0',
            ]);
            expect(table.records[3].first, '26 Nov 2026');
            expect(
              table.records[3].skip(layout.numericFrom),
              everyElement('0'),
            );
            expect(table.records[1][1], 'QA-001');
            expect(table.records[2][1], 'QA-002');
            expect(table.records[0][3], isNot(contains('ordered')));
          } else {
            expect(
              layout.sections.first.tables.last.records.first.last,
              shift == Shift.morning ? '37.875' : '34.625',
            );
          }
          expect(
            layout.sections.expand((s) => s.tables).expand((t) => t.records),
            everyElement(hasLength(layout.columns.length)),
          );
          final sample = shift?.name ?? 'both';
          final grouping = byDia ? 'dia' : 'job';
          await checkPdf(data, 'shift-$sample-$grouping');
        }
      },
    );
  }

  test(
    'a period with no production still exports zeroes for every registered DIA',
    () async {
      final data = report(
        ReportRequest(
          kind: ReportKind.shift,
          start: date,
          end: end,
          byDia: true,
          isRange: true,
        ),
        [],
        [],
      );
      final layout = PdfReportLayout(data);
      expect(data.period, 0);
      expect(layout.sections.single.tables, hasLength(3));
      expect(layout.recordCount, 9);
      expect(layout.sections.single.tables.first.records.first, [
        '25 Nov 2026',
        '',
        '',
        'No production',
        '0',
        '0',
        '0',
        '0',
      ]);
      await checkPdf(data, 'zero-range');
    },
  );
}
