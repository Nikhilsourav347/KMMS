import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/features/reports/pdf_report.dart';
import 'package:ukm/features/reports/pdf_report_layout.dart';
import 'package:ukm/features/reports/report_model.dart';

const _job = {'job-1': 'QA-001'};
const _date = '2026-11-25';

RowData _day({
  String date = _date,
  int program = 1,
  String job = 'job-1',
  String dia = '28RIB',
  String design = 'Single jersey',
  String loop = '2.8',
  Object day = '2.125',
  Object night = '3.250',
  Object cumulative = '15.375',
}) => {
  'production_date': date,
  'job_id': job,
  'job_number': job == 'job-1' ? 'QA-001' : 'QA-002',
  'party': 'Fixture party',
  'program_id': '$job-$program',
  'program_position': program,
  'dia': dia,
  'specification': design,
  'loop_length': loop,
  'morning_kg': day,
  'night_kg': night,
  'cumulative_kg': cumulative,
  'ordered_kg': '50.000',
};

RowData _program(RowData day, {Object balance = '34.625'}) => {
  ...day,
  'id': day['program_id'],
  'position': day['program_position'],
  'job_date': '2026-11-20',
  'yarn': '60s dyed cotton and recycled polyester blend',
  'balance_kg': balance,
  'completed': false,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final date = DateTime(2026, 11, 25);

  ReportData report(
    ReportRequest request,
    List<RowData> days, {
    List<RowData> programs = const [],
    List<RowData> entries = const [],
  }) => ReportData(
    request,
    {'days': days, 'programs': programs, 'entries': entries},
    generated: DateTime.utc(2026, 11, 25, 6),
    reference: 'UKM-QA-001',
  );

  Future<void> checkPdf(ReportData data, {String prefix = ''}) async {
    final bytes = await buildReportPdf(data);
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    expect(bytes.length, greaterThan(10000));
    final directory = Platform.environment['UKM_PDF_QA_DIR'];
    if (directory != null) {
      await Directory(directory).create(recursive: true);
      await File(
        '$directory/$prefix${data.request.filename}',
      ).writeAsBytes(bytes);
    }
  }

  for (final breakdown in [false, true]) {
    test(
      'Job-wise PDF groups production by DIA with breakdown $breakdown',
      () async {
        final days = [
          for (var i = 1; i <= 39; i++)
            _day(
              program: i,
              design: 'Long test design for checking column wrapping',
            ),
          _day(program: 40, dia: '32', design: 'Rib', loop: '3.15'),
          _day(date: '2026-11-26', day: 1, night: 0, cumulative: '16.375'),
        ];
        final data = report(
          ReportRequest(
            kind: ReportKind.job,
            jobs: _job,
            showShiftBreakdown: breakdown,
          ),
          days,
          programs: [
            for (final (i, row) in days.take(40).indexed)
              _program(row, balance: i == 0 ? '33.625' : '34.625'),
          ],
        );
        final layout = PdfReportLayout(data);
        final section = layout.sections.single;
        expect(section.tables.map((table) => table.title), [
          'DIA 28RIB',
          'DIA 32',
        ]);
        expect(section.tables.first.records.length, 40);
        expect(section.tables.first.totals, [
          ('DIA 28RIB Production Total', 210625),
          ('DIA 28RIB Remaining Balance', 1349375),
        ]);
        expect(
          section.details,
          contains(('DIA 32 · Program 40', 'Rib · Loop Length 3.15')),
        );
        expect(section.totals, [
          ('Total Ordered Quantity', 2000000),
          ('Total Produced Quantity', 216000),
          ('Remaining Job Balance', 1384000),
        ]);
        expect(layout.columns.skip(6), [
          if (breakdown) ...[
            'Day Shift Production (kg)',
            'Night Shift Production (kg)',
            'Total Production (kg)',
          ] else
            'Production Quantity (kg)',
          'Cumulative Production (kg)',
          'Remaining Balance (kg)',
        ]);
        await checkPdf(data, prefix: breakdown ? 'split_' : 'combined_');
      },
    );
  }

  test(
    'Date Range Job Number-wise PDF keeps separate job and DIA totals and historical balance',
    () async {
      final days = [
        _day(),
        _day(
          program: 2,
          dia: '32',
          day: 1,
          night: 0,
          cumulative: 14,
          loop: '3.15',
        ),
        _day(job: 'job-2', day: 5, night: 0, cumulative: 6, design: 'Rib'),
      ];
      final data = report(
        ReportRequest(
          kind: ReportKind.range,
          start: date,
          end: DateTime(2026, 11, 27),
          jobs: {..._job, 'job-2': 'QA-002'},
          dias: ['28RIB', '32'],
          showShiftBreakdown: true,
        ),
        [
          _day(date: '2026-11-24', day: 10, night: 0, cumulative: 10),
          ...days,
          _day(date: '2026-11-28', day: 8, night: 0, cumulative: '23.375'),
        ],
        programs: [
          _program(days[0]),
          _program(days[1], balance: 36),
          _program(days[2], balance: 44),
        ],
      );
      final layout = PdfReportLayout(data);
      expect(layout.sections.map((section) => section.title), [
        'Job QA-001',
        'Job QA-002',
      ]);
      expect(layout.sections.first.tables.map((table) => table.title), [
        'DIA 28RIB',
        'DIA 32',
      ]);
      expect(layout.sections.first.tables.first.records.single.skip(6), [
        '5.375',
        '15.375',
        '34.625',
      ]);
      expect(layout.sections.first.totals, [
        ('Job QA-001 Period Production', 6375),
      ]);
      expect(layout.sections.last.totals, [
        ('Job QA-002 Period Production', 5000),
      ]);
      expect(layout.totals, [('Grand Total Production', 11375)]);
      expect(layout.columns.skip(6), [
        'Production Quantity (kg)',
        'Cumulative Production (kg)',
        'Remaining Balance (kg)',
      ]);
      await checkPdf(data);
    },
  );

  for (final shift in [Shift.morning, Shift.night, null]) {
    test(
      '${shift?.label ?? 'Both'} shifts have detailed screen rows and compact PDF balances',
      () async {
        final data = report(
          ReportRequest(
            kind: ReportKind.shift,
            start: date,
            end: date,
            shift: shift,
          ),
          [
            _day(date: '2026-11-24', day: 10, night: 0, cumulative: 10),
            _day(),
            _day(date: '2026-11-26', day: 100, night: 0, cumulative: '115.375'),
          ],
        );
        final layout = PdfReportLayout(data);
        final (headings, cells, balance, totals) = switch (shift) {
          Shift.morning => (
            ['Day Shift Production (kg)'],
            ['2.125'],
            '37.875',
            [
              ('Total Day Shift Production', 2125),
              ('Overall Production', 2125),
            ],
          ),
          Shift.night => (
            ['Night Shift Production (kg)'],
            ['3.25'],
            '34.625',
            [
              ('Total Night Shift Production', 3250),
              ('Overall Production', 3250),
            ],
          ),
          null => (
            [
              'Day Shift Production (kg)',
              'Night Shift Production (kg)',
              'Total Production (kg)',
            ],
            ['2.125', '3.25', '5.375'],
            '34.625',
            [
              ('Total Day Shift Production', 2125),
              ('Total Night Shift Production', 3250),
              ('Overall Production', 5375),
            ],
          ),
        };
        expect(layout.columns.take(5), [
          'Job Number',
          'Party Name',
          'DIA',
          'Program',
          'Design',
        ]);
        expect(layout.columns.skip(5), [...headings, 'Remaining Balance (kg)']);
        expect(layout.sections.single.tables.single.records.single.skip(5), [
          ...cells,
          balance,
        ]);
        expect(layout.totals, totals);
        final preview = data.sections.single.records.single;
        expect(
          data.columns,
          containsAll([
            'Loop Length',
            'Ordered Quantity (kg)',
            'Cumulative Production (kg)',
          ]),
        );
        expect(preview[7], '2.8');
        expect(
          preview[preview.length - 2],
          shift == Shift.morning ? '12.125' : '15.375',
        );
        expect(preview.last, balance);
        await checkPdf(data);
      },
    );
  }

  test(
    'The selected shift retains recorded zero and omits unrecorded shifts',
    () {
      final zero = _day(day: 0, cumulative: '13.250');
      final data = report(
        ReportRequest(
          kind: ReportKind.shift,
          start: date,
          end: date,
          shift: Shift.morning,
        ),
        [zero, _day(program: 2, day: 0)],
        entries: [
          {...zero, 'shift': 'morning', 'quantity_kg': 0},
        ],
      );
      expect(
        PdfReportLayout(
          data,
        ).sections.single.tables.single.records.single.skip(5),
        ['0', '40'],
      );
      expect(data.production.single.cumulative, 10000);
    },
  );

  test(
    'DIA-wise PDF shows each daily total once, individual programs, and dates without production',
    () async {
      final data = report(
        ReportRequest(
          kind: ReportKind.range,
          start: date,
          end: DateTime(2026, 11, 27),
          dias: ['30A', '28RIB'],
          diaTables: true,
        ),
        [
          _day(date: '2026-11-24', day: 10, night: 0, cumulative: 10),
          _day(),
          _day(
            program: 2,
            day: 1,
            night: 0,
            cumulative: 1,
            design: 'Interlock',
          ),
          _day(job: 'job-2', day: 7, night: 0, cumulative: 8, design: 'Rib'),
          _day(date: '2026-11-27', dia: '30A', day: 3, night: 0, cumulative: 3),
          _day(date: '2026-11-28', day: 10, night: 0, cumulative: '25.375'),
          _day(dia: '24', day: 10, night: 0, cumulative: 10),
        ],
      );
      final layout = PdfReportLayout(data);
      expect(layout.columns, [
        'Date',
        'Job Number',
        'Party Name',
        'DIA',
        'Design',
        'Production Quantity (kg)',
        'Daily Total (kg)',
      ]);
      final tables = layout.sections.single.tables;
      expect(tables.map((table) => table.title), ['DIA 28RIB', 'DIA 30A']);
      expect(tables.first.records, [
        [
          '25 Nov 2026',
          'QA-001',
          'Fixture party',
          '28RIB',
          'Single jersey',
          '5.375',
          '13.375',
        ],
        ['', 'QA-001', 'Fixture party', '28RIB', 'Interlock', '1', ''],
        ['', 'QA-002', 'Fixture party', '28RIB', 'Rib', '7', ''],
        ['26 Nov 2026', 'No Production', '', '28RIB', '', '0', '0'],
        ['27 Nov 2026', 'No Production', '', '28RIB', '', '0', '0'],
      ]);
      expect(tables.first.totals, [('DIA 28RIB Production Total', 13375)]);
      expect(tables.last.records.last, [
        '27 Nov 2026',
        'QA-001',
        'Fixture party',
        '30A',
        'Single jersey',
        '3',
        '3',
      ]);
      expect(tables.last.totals, [('DIA 30A Production Total', 3000)]);
      expect(layout.totals, [('Grand Total Production', 16375)]);
      expect(
        data.columns,
        containsAll([
          'Day Shift Production (kg)',
          'Night Shift Production (kg)',
          'Cumulative Production (kg)',
          'Remaining Balance Quantity (kg)',
        ]),
      );
      expect(
        data.sections.map(
          (section) => (data.jobs[section.jobId], section.title),
        ),
        [
          ('QA-001', 'DIA 28RIB'),
          ('QA-001', 'DIA 30A'),
          ('QA-002', 'DIA 28RIB'),
        ],
      );
      expect(data.sections.first.records.map((row) => row.last), [
        '5.375',
        '6.375',
      ]);
      expect(data.sections.last.records.single.last, '13.375');
      await checkPdf(data);
    },
  );

  test('DIA-wise PDF can export a selected range with no entries', () async {
    final data = report(
      ReportRequest(
        kind: ReportKind.range,
        start: date,
        end: date,
        dias: ['30A'],
        diaTables: true,
      ),
      [],
    );
    final layout = PdfReportLayout(data);
    expect(data.canExport, isTrue);
    expect(layout.sections.single.tables.single.records.single.last, '0');
    expect(layout.totals, [('Grand Total Production', 0)]);
    await checkPdf(data, prefix: 'empty_');
  });
}
