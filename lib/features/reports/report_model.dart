import 'package:intl/intl.dart';

import '../../core/domain.dart';

enum ReportKind {
  job('Job-wise Report', 'JOB-WISE PRODUCTION REPORT'),
  shift('Date & Shift-wise Report', 'DATE & SHIFT-WISE PRODUCTION REPORT');

  const ReportKind(this.label, this.heading);
  final String label;
  final String heading;
}

final _reportDate = DateFormat('dd/MM/yyyy');

class ReportRequest {
  const ReportRequest({
    required this.kind,
    this.start,
    this.end,
    this.isRange = false,
    this.shift,
    this.partyId,
    this.partyName,
    this.jobId,
    this.jobNumber,
    this.dia,
  });

  final ReportKind kind;
  final DateTime? start, end;
  final bool isRange;
  final Shift? shift;
  final String? partyId, partyName, jobId, jobNumber, dia;

  bool get isShift => kind == ReportKind.shift;
  String get title => kind.label;
  String? get productionPeriod => switch (start) {
    final date? when isRange =>
      '${_reportDate.format(date)} to ${_reportDate.format(end!)}',
    final date? => _reportDate.format(date),
    null => null,
  };

  List<String> get filters => [
    'Production date · ${productionPeriod ?? 'All Dates'}',
    if (isShift)
      'Shift · ${shift?.label ?? 'Both'}'
    else ...[
      if (partyName case final name?) 'Party · $name',
      jobNumber == null ? 'All Jobs' : 'Job · $jobNumber',
      dia == null ? 'All DIA' : 'DIA $dia',
    ],
  ];

  String get filename {
    final scope = switch (kind) {
      ReportKind.job =>
        'Job_${partyName ?? 'Production'}_${jobNumber ?? 'All'}'
            '${dia == null ? '' : '_DIA_$dia'}'
            '${start == null ? '' : '_${isoDate(start!)}'}',
      ReportKind.shift =>
        'Daily_${shift?.label ?? 'Both'}_${isoDate(start!)}'
            '${isRange ? '_to_${isoDate(end!)}' : ''}',
    };
    final safe = scope.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
    return 'UKM_${safe.length > 96 ? safe.substring(0, 96) : safe}_Report.pdf';
  }
}

typedef ReportField = (String, String);
typedef ReportTotal = (String, int);

class ReportSection {
  const ReportSection({
    required this.title,
    required this.records,
    this.info = const [],
    this.summary = const [],
    this.reason,
    this.dailyTotal,
  });

  final String title;
  final List<List<String>> records;
  final List<ReportField> info, summary;
  final String? reason;
  final ReportTotal? dailyTotal;
}

class _ProductionRecord {
  const _ProductionRecord(this.data, this.program, this.job);
  final RowData data, program, job;

  String get date => data['production_date'] as String;
  Shift get shift => Shift.values.byName(data['shift'] as String);
  String get jobNumber => cellText(job['job_number']);
  String get party => cellText(job['party']);
  String get design => cellText(program['specification']);
  int get quantity => grams(data['quantity_kg']);
  int get cumulative => grams(data['cumulative_kg']);
  int get balance => grams(data['balance_kg']);
}

class ReportData {
  ReportData(this.request, RowData payload, {List<RowData> machines = const []})
    : _jobs = {
        for (final job in rows(payload['jobs'])) job['id'] as String: job,
      },
      _programs = {
        for (final program in rows(payload['programs']))
          program['id'] as String: program,
      },
      _entries = rows(payload['entries']),
      _ribDias = registeredRibDias(machines);

  final ReportRequest request;
  final Map<String, RowData> _jobs, _programs;
  final List<RowData> _entries;
  final Set<String> _ribDias;

  late final List<_ProductionRecord> _production = [
    for (final entry in _entries)
      if (_programs[entry['program_id']] case final program?)
        if (_jobs[program['job_id']] case final job?)
          _ProductionRecord(entry, program, job),
  ]..sort(_compareProduction);

  List<String> get columns => request.isShift
      ? const [
          'S.No',
          'Job No.',
          'Party Name',
          'Design',
          'Shift',
          'Production (kg)',
        ]
      : const [
          'S.No',
          'Date',
          'Shift',
          'Production (kg)',
          'Cumulative (kg)',
          'Balance (kg)',
        ];
  int get numericFrom => request.isShift ? 5 : 3;
  List<double> get columnWeights => request.isShift
      ? const [.55, .9, 1.7, 2, .75, 1.1]
      : const [.55, 1.2, .72, 1.15, 1.15, 1];
  int get recordCount => _production.length;
  bool get canExport => sections.isNotEmpty;
  late final int period = _production.fold(
    0,
    (sum, record) => sum + record.quantity,
  );
  ReportTotal get grandTotal => (
    request.isShift && request.isRange
        ? 'TOTAL PRODUCTION OF DATE RANGE'
        : 'TOTAL PRODUCTION',
    period,
  );

  late final List<ReportSection> sections = request.isShift
      ? _dateSections()
      : _programSections();

  int _comparePrograms(RowData a, RowData b) {
    final order = compareProgramDias(a, b, ribDias: _ribDias);
    return order != 0 ? order : cellText(a['id']).compareTo(cellText(b['id']));
  }

  int _compareProduction(_ProductionRecord a, _ProductionRecord b) {
    final date = a.date.compareTo(b.date);
    if (date != 0) return date;
    final shift = a.shift.index.compareTo(b.shift.index);
    if (shift != 0) return shift;
    final job = a.jobNumber.compareTo(b.jobNumber);
    return job != 0 ? job : _comparePrograms(a.program, b.program);
  }

  List<ReportSection> _dateSections() {
    final first = request.start;
    if (first == null) return [];
    final end = request.end ?? first;
    final byDate = <String, List<_ProductionRecord>>{};
    for (final record in _production) {
      (byDate[record.date] ??= []).add(record);
    }
    return [
      for (
        var date = first;
        !date.isAfter(end);
        date = DateTime(date.year, date.month, date.day + 1)
      )
        _dateSection(date, byDate[isoDate(date)] ?? const []),
    ];
  }

  ReportSection _dateSection(DateTime date, List<_ProductionRecord> records) =>
      ReportSection(
        title: 'Date: ${_reportDate.format(date)}',
        records: [
          for (final (index, record) in records.indexed)
            [
              '${index + 1}',
              record.jobNumber,
              record.party,
              record.design,
              record.shift.label,
              kg(record.quantity),
            ],
        ],
        dailyTotal: (
          'Total Production of the Day',
          records.fold(0, (sum, record) => sum + record.quantity),
        ),
      );

  List<ReportSection> _programSections() {
    final programsByJob = <Object?, List<RowData>>{};
    for (final program in _programs.values) {
      (programsByJob[program['job_id']] ??= []).add(program);
    }
    final recordsByProgram = <Object?, List<_ProductionRecord>>{};
    for (final record in _production) {
      (recordsByProgram[record.program['id']] ??= []).add(record);
    }
    return [
      for (final job in _jobs.values)
        for (final program
            in (programsByJob[job['id']] ?? <RowData>[])
              ..sort(_comparePrograms))
          _programSection(
            job,
            program,
            recordsByProgram[program['id']] ?? const [],
          ),
    ];
  }

  ReportSection _programSection(
    RowData job,
    RowData program,
    List<_ProductionRecord> records,
  ) {
    final period = records.fold(0, (sum, record) => sum + record.quantity);
    final ordered = grams(program['ordered_kg']);
    final cumulative = grams(program['produced_kg']);
    final completed = program['completed'] == true;
    final pending = grams(program['balance_kg']);
    final reason = program['completion_reason'] as String?;
    return ReportSection(
      title: 'DIA ${program['dia']} · Program ${program['position']}',
      info: [
        ('Job Number', cellText(job['job_number'])),
        ('Party Name', cellText(job['party'])),
        ('DIA', cellText(program['dia'])),
        ('Design', cellText(program['specification'])),
        ('Loop Length', cellText(program['loop_length'])),
        ('Ordered Quantity', '${kg(ordered)} kg'),
      ],
      records: [
        for (final (index, record) in records.indexed)
          [
            '${index + 1}',
            _reportDate.format(DateTime.parse(record.date)),
            record.shift.label,
            kg(record.quantity),
            kg(record.cumulative),
            kg(record.balance),
          ],
      ],
      summary: [
        ('Ordered Quantity', '${kg(ordered)} kg'),
        ('Total Production for Selected Period', '${kg(period)} kg'),
        if (period != cumulative)
          ('Cumulative Production', '${kg(cumulative)} kg'),
        if (completed) ...[
          (
            'Accepted Production Shortage',
            '${kg(grams(program['loss_kg']))} kg',
          ),
          ('Excess Production', '${kg(grams(program['excess_kg']))} kg'),
        ],
        ('Pending Quantity', '${kg(pending)} kg'),
        (
          'Completion Status',
          completed
              ? 'Completed'
              : program['ready'] == true
              ? 'Ready to Complete'
              : 'Pending',
        ),
      ],
      reason: completed && reason != null && reason.trim().isNotEmpty
          ? reason
          : null,
    );
  }
}
