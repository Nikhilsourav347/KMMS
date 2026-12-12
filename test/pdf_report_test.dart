import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/features/reports/pdf_report.dart';
import 'package:ukm/features/reports/report_model.dart';

const _date = '2026-11-25';
const _party = 'Sundaram Textiles & Industrial Knitting Partners';
const _longDesign =
    'Long repeat single jersey with a reinforced diagonal weave and a contrasting edge stitch';
const _job = {'id': 'job-1', 'job_number': 'QA-001', 'party': _party};

RowData _program(
  String id,
  int position,
  String dia,
  String design, {
  Object produced = 50,
  Object balance = 0,
  bool completed = false,
  String? reason,
  Object loss = 0,
  Object excess = 0,
}) => {
  'id': id,
  'job_id': 'job-1',
  'position': position,
  'dia': dia,
  'specification': design,
  'loop_length': '2.80',
  'ordered_kg': 50,
  'produced_kg': produced,
  'balance_kg': balance,
  'completed': completed,
  'completion_reason': reason,
  'loss_kg': loss,
  'excess_kg': excess,
};

RowData _entry(
  String program,
  String date,
  Shift shift,
  Object quantity, {
  Object cumulative = 0,
  Object balance = 0,
}) => {
  'program_id': program,
  'production_date': date,
  'shift': shift.name,
  'quantity_kg': quantity,
  'cumulative_kg': cumulative,
  'balance_kg': balance,
};

Future<void> _checkPdf(ReportData data, String name) async {
  final bytes = await buildReportPdf(data);
  expect(String.fromCharCodes(bytes.take(4)), '%PDF');
  expect(bytes.length, greaterThan(10000));
  final directory = Platform.environment['UKM_PDF_QA_DIR'];
  if (directory != null) {
    await Directory(directory).create(recursive: true);
    await File('$directory/$name.pdf').writeAsBytes(bytes);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final start = DateTime(2026, 11, 25);
  final end = DateTime(2026, 11, 27);
  final programs = [
    _program(
      'p1',
      1,
      '26',
      _longDesign,
      produced: '47.125',
      completed: true,
      loss: '2.875',
      reason: 'Yarn losses',
    ),
    _program(
      'p2',
      2,
      '26',
      'Loop knit',
      produced: '52.5',
      completed: true,
      excess: '2.5',
      reason: 'Extra final roll',
    ),
    _program('p3', 3, '28A RIB', 'Lycra rib', produced: 5, balance: 45),
  ];
  final entries = [
    _entry('p3', '2026-11-27', Shift.night, 5, cumulative: 5, balance: 45),
    _entry(
      'p1',
      _date,
      Shift.night,
      '12.125',
      cumulative: '47.125',
      balance: '2.875',
    ),
    _entry('p2', _date, Shift.morning, '52.5', cumulative: '52.5', balance: 0),
    _entry('p1', '2026-11-24', Shift.night, 30, cumulative: 30, balance: 20),
    _entry('p1', _date, Shift.morning, 5, cumulative: 35, balance: 15),
    _entry('p2', _date, Shift.night, 0, cumulative: '52.5', balance: 0),
  ];

  ReportData report(
    ReportRequest request, {
    List<RowData>? lines,
    List<RowData>? orders,
    List<RowData>? jobs,
  }) => ReportData(request, {
    'jobs': jobs ?? [_job],
    'programs': orders ?? programs,
    'entries': lines ?? entries,
  });

  test(
    'job history separates matching DIAs by program and reports the saved variances',
    () async {
      final data = report(
        const ReportRequest(kind: ReportKind.job, partyName: _party),
      );
      expect(data.columns, [
        'S.No',
        'Date',
        'Shift',
        'Production (kg)',
        'Cumulative (kg)',
        'Balance (kg)',
      ]);
      expect(data.sections.map((section) => section.title), [
        'DIA 26 · Program 1',
        'DIA 26 · Program 2',
        'DIA 28A RIB · Program 3',
      ]);
      final first = data.sections.first;
      expect(first.info, [
        ('Job Number', 'QA-001'),
        ('Party Name', _party),
        ('DIA', '26'),
        ('Design', _longDesign),
        ('Loop Length', '2.80'),
        ('Ordered Quantity', '50 kg'),
      ]);
      expect(first.records, [
        ['1', '24/11/2026', 'Night', '30', '30', '20'],
        ['2', '25/11/2026', 'Day', '5', '35', '15'],
        ['3', '25/11/2026', 'Night', '12.125', '47.125', '2.875'],
      ]);
      expect(
        first.summary,
        containsAll([
          ('Accepted Production Shortage', '2.875 kg'),
          ('Pending Quantity', '0 kg'),
          ('Completion Status', 'Completed'),
        ]),
      );
      expect(first.reason, 'Yarn losses');
      expect(
        data.sections[1].summary,
        contains(('Excess Production', '2.5 kg')),
      );
      expect(data.sections[1].records.last[3], '0');
      expect(
        data.sections[2].summary.map((field) => field.$1),
        isNot(contains('Excess Production')),
      );
      expect(data.grandTotal, ('TOTAL PRODUCTION', grams('104.625')));
      expect(
        reportFormat(data.request).width,
        lessThan(reportFormat(data.request).height),
      );
      await _checkPdf(data, 'job-all-dates');
    },
  );

  test(
    'specific date keeps historical cumulative amounts and ignores later completion',
    () async {
      final data = report(
        ReportRequest(
          kind: ReportKind.job,
          start: start,
          end: start,
          jobNumber: 'QA-001',
          dia: '26',
        ),
        orders: [
          _program(
            'p1',
            1,
            '26',
            _longDesign,
            produced: '47.125',
            balance: '2.875',
          ),
        ],
        lines: entries
            .where(
              (entry) =>
                  entry['program_id'] == 'p1' &&
                  entry['production_date'] == _date,
            )
            .toList(),
      );
      final section = data.sections.single;
      expect(section.records.map((row) => row[1]), everyElement('25/11/2026'));
      expect(
        section.summary,
        containsAll([
          ('Total Production for Selected Period', '17.125 kg'),
          ('Cumulative Production', '47.125 kg'),
          ('Pending Quantity', '2.875 kg'),
          ('Completion Status', 'Pending'),
        ]),
      );
      expect(section.reason, isNull);
      expect(data.period, grams('17.125'));
      expect(data.request.filters.first, 'Production date · 25/11/2026');
      await _checkPdf(data, 'job-specific-date');
    },
  );

  for (final shift in [null, ...Shift.values]) {
    for (final range in [false, true]) {
      test(
        'date report ${range ? 'range' : 'single'} · ${shift?.label ?? 'Both'}',
        () async {
          final data = report(
            ReportRequest(
              kind: ReportKind.shift,
              start: start,
              end: range ? end : start,
              isRange: range,
              shift: shift,
            ),
            lines: entries
                .where(
                  (entry) =>
                      (shift == null || entry['shift'] == shift.name) &&
                      (entry['production_date'] == _date ||
                          (range && entry['production_date'] == '2026-11-27')),
                )
                .toList(),
          );
          expect(data.columns, [
            'S.No',
            'Job No.',
            'Party Name',
            'Design',
            if (shift != Shift.night) 'Day Shift (kg)',
            if (shift != Shift.morning) 'Night Shift (kg)',
            'Total Production (kg)',
          ]);
          expect(data.sections.map((section) => section.title), [
            'Date: 25/11/2026',
            if (range) ...['Date: 26/11/2026', 'Date: 27/11/2026'],
          ]);
          final first = data.sections.first;
          final total = shift == Shift.morning
              ? '57.5'
              : shift == Shift.night
              ? '12.125'
              : '69.625';
          expect(first.dailyTotal, (
            'Total Production of the Day',
            grams(total),
          ));
          expect(first.records, [
            [
              '1',
              'QA-001',
              _party,
              _longDesign,
              if (shift != Shift.night) '5',
              if (shift != Shift.morning) '12.125',
              shift == Shift.morning
                  ? '5'
                  : shift == Shift.night
                  ? '12.125'
                  : '17.125',
            ],
            [
              '2',
              'QA-001',
              _party,
              'Loop knit',
              if (shift != Shift.night) '52.5',
              if (shift != Shift.morning) '0',
              shift == Shift.night ? '0' : '52.5',
            ],
          ]);
          expect(first.shiftTotals, [
            if (shift != Shift.night) ('Day Shift Production', grams('57.5')),
            if (shift != Shift.morning)
              ('Night Shift Production', grams('12.125')),
          ]);
          expect(data.numericFrom, 4);
          expect(data.columnWeights, hasLength(data.columns.length));
          final otherDay = range && shift != Shift.morning ? grams(5) : 0;
          if (range) {
            expect(data.sections[1].records, isEmpty);
            expect(data.sections[1].dailyTotal!.$2, 0);
            expect(
              data.sections[1].shiftTotals.map((total) => total.$2),
              everyElement(0),
            );
            if (shift != Shift.morning) {
              expect(data.sections[2].records.single, [
                '1',
                'QA-001',
                _party,
                'Lycra rib',
                if (shift == null) '0',
                '5',
                '5',
              ]);
            }
          }
          expect(data.grandTotal, (
            range ? 'TOTAL PRODUCTION OF DATE RANGE' : 'TOTAL PRODUCTION',
            grams(total) + otherDay,
          ));
          expect(
            reportFormat(data.request).width,
            greaterThan(reportFormat(data.request).height),
          );
          await _checkPdf(
            data,
            'daily-${range ? 'range' : 'single'}-${shift?.name ?? 'both'}',
          );
        },
      );
    }
  }

  test(
    'daily aggregation keeps dates, job identities and matching program designs separate',
    () async {
      final next = DateTime(2026, 11, 26);
      final data = report(
        ReportRequest(
          kind: ReportKind.shift,
          start: start,
          end: next,
          isRange: true,
        ),
        jobs: [
          _job,
          {..._job, 'id': 'job-2', 'party': 'Another party'},
        ],
        orders: [
          _program('same-1', 1, '26', 'Matching design'),
          _program('same-2', 2, '26', 'Matching design'),
          {
            ..._program('same-3', 1, '26', 'Matching design'),
            'job_id': 'job-2',
          },
        ],
        lines: [
          _entry('same-1', _date, Shift.morning, '0.125'),
          _entry('same-1', _date, Shift.morning, '0.375'),
          _entry('same-1', _date, Shift.night, '0.7'),
          _entry('same-2', _date, Shift.night, 2),
          _entry('same-3', _date, Shift.morning, 3),
          _entry('same-1', '2026-11-26', Shift.morning, 4),
          _entry('same-1', '2026-11-26', Shift.night, 5),
          _entry('same-1', '2026-11-24', Shift.morning, 100),
          _entry('same-1', '2026-11-27', Shift.night, 100),
        ],
      );
      expect(data.sections.first.records, [
        ['1', 'QA-001', _party, 'Matching design', '0.5', '0.7', '1.2'],
        ['2', 'QA-001', _party, 'Matching design', '0', '2', '2'],
        ['3', 'QA-001', 'Another party', 'Matching design', '3', '0', '3'],
      ]);
      expect(data.sections.last.records, [
        ['1', 'QA-001', _party, 'Matching design', '4', '5', '9'],
      ]);
      expect(data.recordCount, 4);
      expect(data.sections.first.shiftTotals, [
        ('Day Shift Production', grams('3.5')),
        ('Night Shift Production', grams('2.7')),
      ]);
      expect(data.sections.first.dailyTotal!.$2, grams('6.2'));
      expect(data.sections.last.dailyTotal!.$2, grams(9));
      expect(data.period, grams('15.2'));
      for (final section in data.sections) {
        expect(
          section.records.fold<int>(0, (sum, row) => sum + grams(row.last)),
          section.dailyTotal!.$2,
        );
        for (final row in section.records) {
          expect(grams(row[4]) + grams(row[5]), grams(row[6]));
        }
      }
      await _checkPdf(data, 'daily-program-identities');
    },
  );

  for (final shift in Shift.values) {
    test(
      'selected ${shift.label} excludes other shifts from rows and totals',
      () {
        final data = report(
          ReportRequest(
            kind: ReportKind.shift,
            start: start,
            end: start,
            shift: shift,
          ),
        );
        expect(data.period, grams(shift == Shift.morning ? '57.5' : '12.125'));
        expect(data.sections.single.records, everyElement(hasLength(6)));
        for (final row in data.sections.single.records) {
          expect(row[4], row[5]);
        }
      },
    );
  }

  test(
    'no production still generates a dated report and a zero total',
    () async {
      final data = report(
        ReportRequest(kind: ReportKind.shift, start: start, end: start),
        lines: [],
      );
      expect(data.canExport, isTrue);
      expect(data.sections.single.records, isEmpty);
      expect(data.grandTotal, ('TOTAL PRODUCTION', 0));
      await _checkPdf(data, 'daily-empty');
    },
  );

  test('long daily tables generate a multi-page PDF', () async {
    final many = [
      for (var index = 0; index < 85; index++)
        _program('many-$index', index + 1, '26', _longDesign),
    ];
    final data = report(
      ReportRequest(kind: ReportKind.shift, start: start, end: start),
      orders: many,
      lines: [
        for (final order in many)
          _entry(order['id'] as String, _date, Shift.morning, '1.125'),
      ],
    );
    expect(data.sections.single.records, hasLength(85));
    expect(data.period, 95625);
    await _checkPdf(data, 'daily-multipage');
  });
}
