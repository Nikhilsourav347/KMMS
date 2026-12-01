import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/features/reports/pdf_report.dart';
import 'package:ukm/features/reports/report_model.dart';

const _job = {'job-1': 'QA-001'};
const _date = '2026-11-25';

RowData _day({
  String date = _date,
  int program = 1,
  String job = 'job-1',
  String dia = '28RIB',
  Object day = '2.125',
  Object night = '3.250',
  Object cumulative = '15.375',
  Object ordered = '50.000',
}) => {
  'production_date': date,
  'job_id': job,
  'job_number': job == 'job-1' ? 'QA-001' : 'QA-002',
  'party': 'Fixture party',
  'program_id': '$job-$program',
  'program_position': program,
  'dia': dia,
  'specification': 'Single jersey with a long design name to check wrapping',
  'morning_kg': day,
  'night_kg': night,
  'cumulative_kg': cumulative,
  'ordered_kg': ordered,
};

RowData _program(int position) => {
  ..._day(program: position),
  'id': 'job-1-$position',
  'job_date': '2026-11-20',
  'yarn': '60s dyed cotton and recycled polyester blend',
  'balance_kg': '34.625',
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

  for (final kind in ReportKind.values) {
    for (final breakdown in [false, true]) {
      test('${kind.label} PDF renders with shift breakdown $breakdown', () async {
        final request = ReportRequest(
          kind: kind,
          start: kind == ReportKind.job ? null : date,
          end: switch (kind) {
            ReportKind.job => null,
            ReportKind.range => DateTime(2026, 11, 27),
            ReportKind.shift => date,
          },
          shift: kind == ReportKind.shift ? Shift.morning : null,
          jobs: kind == ReportKind.shift ? const {} : _job,
          showShiftBreakdown: breakdown,
        );
        final data = report(
          request,
          [for (var i = 1; i <= 40; i++) _day(program: i)],
          programs: [for (var i = 1; i <= 40; i++) _program(i)],
        );
        expect(data.recordCount, 40);
        expect(data.columns.skip(ReportData.identityHeaders.length), [
          if (breakdown) ...[
            'Day Shift (kg)',
            'Night Shift (kg)',
            'Total Production (kg)',
          ] else
            'Production Quantity (kg)',
          'Cumulative Production (kg)',
          'Remaining Balance Quantity (kg)',
        ]);
        expect(request.filename, switch (kind) {
          ReportKind.job => 'UKM_Job_QA-001_Production_Report.pdf',
          ReportKind.shift => 'UKM_Day_Shift_Report_2026-11-25.pdf',
          ReportKind.range => 'UKM_Job_Report_2026-11-25_to_2026-11-27.pdf',
        });
        final bytes = await buildReportPdf(data);
        expect(String.fromCharCodes(bytes.take(4)), '%PDF');
        expect(bytes.length, greaterThan(10000));
        final directory = Platform.environment['UKM_PDF_QA_DIR'];
        if (directory != null) {
          await Directory(directory).create(recursive: true);
          await File(
            '$directory/${breakdown ? 'split' : 'combined'}_${request.filename}',
          ).writeAsBytes(bytes);
        }
      });
    }
  }

  test(
    'Day, Night and Both use the correct shift quantities and historical balances',
    () {
      for (final shift in [Shift.morning, Shift.night, null]) {
        for (final breakdown in [false, true]) {
          final data = report(
            ReportRequest(
              kind: ReportKind.shift,
              start: date,
              end: date,
              shift: shift,
              showShiftBreakdown: breakdown,
            ),
            [
              _day(date: '2026-11-24', day: 10, night: 0, cumulative: 10),
              _day(),
              _day(
                date: '2026-11-26',
                day: 100,
                night: 0,
                cumulative: '115.375',
              ),
            ],
          );
          List<String> amounts(ReportSection section) => section.records.single
              .skip(ReportData.identityHeaders.length)
              .toList();
          if (shift == Shift.morning) {
            expect(amounts(data.sections.single), [
              if (breakdown) ...['2.125', '—'],
              '2.125',
              '12.125',
              '37.875',
            ]);
            expect(data.period, 2125);
          } else if (shift == Shift.night) {
            expect(amounts(data.sections.single), [
              if (breakdown) ...['—', '3.25'],
              '3.25',
              '15.375',
              '34.625',
            ]);
            expect(data.period, 3250);
          } else if (breakdown) {
            expect(amounts(data.sections[0]), [
              '2.125',
              '—',
              '2.125',
              '12.125',
              '37.875',
            ]);
            expect(amounts(data.sections[1]), [
              '—',
              '3.25',
              '3.25',
              '15.375',
              '34.625',
            ]);
            expect(data.period, 5375);
          } else {
            expect(amounts(data.sections.single), [
              '5.375',
              '15.375',
              '34.625',
            ]);
            expect(data.period, 5375);
          }
        }
      }
    },
  );

  test(
    'the selected shift retains its recorded zero and omits unrecorded shifts',
    () {
      final day = _day(day: 0, cumulative: '13.250');
      final data = report(
        ReportRequest(
          kind: ReportKind.shift,
          start: date,
          end: date,
          shift: Shift.morning,
        ),
        [day, _day(program: 2, day: 0)],
        entries: [
          {...day, 'shift': 'morning', 'quantity_kg': 0},
        ],
      );
      expect(data.sections.single.records.single.skip(6), ['0', '10', '40']);
    },
  );

  test('DIA period totals stay separate from program history and balance', () {
    final data = report(
      ReportRequest(
        kind: ReportKind.range,
        start: date,
        end: DateTime(2026, 11, 26),
        dias: ['30A', '28RIB'],
      ),
      [
        _day(date: '2026-11-24', day: 10, night: 0, cumulative: 10),
        _day(),
        _day(program: 2, day: 1, night: 0, cumulative: 1),
        _day(date: '2026-11-26', job: 'job-2', day: 7, night: 0, cumulative: 8),
        _day(date: '2026-11-26', dia: '30A', day: 3, night: 0, cumulative: 3),
        _day(date: '2026-11-27', day: 10, night: 0, cumulative: '25.375'),
        _day(dia: '24', day: 10, night: 0, cumulative: 10),
      ],
    );
    expect(data.sections.map((section) => section.title), [
      'DIA 28RIB',
      'DIA 30A',
    ]);
    expect(data.sections.first.records.map((row) => row.skip(6).toList()), [
      ['5.375', '15.375', '34.625', '5.375'],
      ['1', '1', '49', '6.375'],
      ['7', '8', '42', '13.375'],
    ]);
    expect(data.sections.last.total, 3000);
    expect(data.period, 16375);
  });
}
