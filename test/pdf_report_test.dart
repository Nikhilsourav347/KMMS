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
    'job history keeps separate programs and historical balances for a selected DIA',
    () async {
      final data = report(
        const ReportRequest(
          kind: ReportKind.job,
          partyId: 'party',
          partyName: _party,
          jobId: 'job-1',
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
      expect(section.total, ('Job QA-001 Production Total', 10750));
      expect(section.details, contains(('DIA', '28')));
      expect(data.request.filterLines(), contains('Party · $_party'));
      expect(data.request.jobDateLabel, 'Production Date · All Dates');
      expect(data.request.filename, contains('QA-001_DIA_28'));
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
    'a selected job date prints only its production and the balance at cutoff',
    () async {
      final data = report(
        ReportRequest(
          kind: ReportKind.job,
          start: date,
          end: date,
          partyId: 'party',
          partyName: _party,
          jobId: 'job-1',
          jobNumber: 'QA-001',
        ),
        programs.take(1).toList(),
        days.take(1).toList(),
      );
      expect(data.request.jobDateLabel, 'Production Date · 25 Nov 2026');
      expect(data.request.filterLines().first, data.request.jobDateLabel);
      final layout = PdfReportLayout(data);
      final table = layout.sections.single.tables.single;
      expect(table.records.single.first, '25 Nov 2026');
      expect(table.records.single.skip(2), ['5.375', '15.375', '34.625']);
      expect(
        layout.sections.single.details,
        contains(('Remaining Balance', '34.625 kg')),
      );
      expect(data.period, 5375);
      await checkPdf(data, 'job-specific-date');
    },
  );

  test(
    'all jobs for a party export complete history with multipage DIA tables',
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
          kind: ReportKind.job,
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
      await checkPdf(data, 'job-party-multipage');
    },
  );

  for (final shift in [Shift.morning, Shift.night, null]) {
    test(
      'shift ${shift?.label ?? 'Both'} uses DIA tables and correct daily and shift totals',
      () async {
        final scoped = [
          for (final row in days)
            {
              ...row,
              if (shift == Shift.morning)
                'cumulative_kg': grams(row['cumulative_kg']) / 1000 - 3.25,
            },
        ];
        for (final isRange in [false, true]) {
          final data = report(
            ReportRequest(
              kind: ReportKind.shift,
              start: date,
              end: isRange ? end : date,
              shift: shift,
              isRange: isRange,
            ),
            programs,
            isRange
                ? scoped
                : scoped
                      .where((row) => row['production_date'] == isoDate(date))
                      .toList(),
          );
          final layout = PdfReportLayout(data);
          expect(layout.columns, [
            if (isRange) 'Date',
            'Job Number',
            'Party Name',
            'Design',
            if (shift != Shift.night) 'Day Shift Production (kg)',
            if (shift != Shift.morning) 'Night Shift Production (kg)',
            if (shift == null) 'Total Production (kg)',
            if (isRange) 'Daily Total (kg)',
          ]);
          expect(layout.numericFrom, isRange ? 4 : 3);
          final output = shift == Shift.morning
              ? 2125
              : shift == Shift.night
              ? 3250
              : 5375;
          final rows = isRange ? 5 : 3;
          expect(data.period, rows * output);
          expect(layout.shiftTotals, [
            if (shift != Shift.night)
              ('Total Day Shift Production', rows * 2125),
            if (shift != Shift.morning)
              ('Total Night Shift Production', rows * 3250),
          ]);
          final sections = layout.sections.single;
          expect(sections.title, isNull);
          expect(sections.details, isEmpty);
          expect(sections.tables.map((table) => table.title), [
            if (isRange) 'DIA 30',
            'DIA 28',
            if (isRange) 'DIA 28A RIB',
          ]);
          if (isRange) {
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
            expect(sections.tables.single.records.map((row) => row.first), [
              'QA-001',
              'QA-001',
              'QA-002',
            ]);
            expect(sections.tables.single.records[1][2], contains('Program 2'));
            expect(sections.tables.single.records.first.last, kg(output));
          }
          expect(
            data.columns,
            containsAll([
              'Cumulative Production (kg)',
              'Remaining Balance (kg)',
            ]),
          );
          expect(
            data.production.first.balance,
            shift == Shift.morning ? 37875 : 34625,
          );
          expect(
            layout.sections.expand((s) => s.tables).expand((t) => t.records),
            everyElement(hasLength(layout.columns.length)),
          );
          final sample = shift?.name ?? 'both';
          final mode = isRange ? 'range' : 'single';
          await checkPdf(data, 'shift-$sample-$mode');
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
