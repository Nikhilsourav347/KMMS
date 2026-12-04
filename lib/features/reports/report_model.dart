import '../../core/domain.dart';

enum ReportKind {
  job('Job-wise', 'Job Production Report'),
  shift('Date and Shift-wise', 'Shift Production Report'),
  range('Date Range', 'Date Range Production Report');

  const ReportKind(this.label, this.title);
  final String label;
  final String title;
}

class ReportRequest {
  ReportRequest({
    required this.kind,
    this.start,
    this.end,
    this.shift,
    Map<String, String> jobs = const {},
    Iterable<String> dias = const [],
    bool diaTables = false,
    bool showShiftBreakdown = false,
  }) : jobs = Map.unmodifiable(jobs),
       dias = List.unmodifiable(sortedDias(dias)),
       byDia = kind == ReportKind.range && (diaTables || dias.isNotEmpty),
       showShiftBreakdown = kind == ReportKind.job && showShiftBreakdown;

  final ReportKind kind;
  final DateTime? start, end;
  final Shift? shift;
  final Map<String, String> jobs;
  final List<String> dias;
  final bool showShiftBreakdown;

  final bool byDia;
  String get title => byDia ? 'DIA-wise Production Report' : kind.title;

  List<String> get filterLines => [
    if (start != null && end != null && start != end)
      'From ${prettyDate(start!)} to ${prettyDate(end!)}'
    else if (start != null)
      prettyDate(start!)
    else
      'All Dates',
    if (kind == ReportKind.shift)
      shift == null ? 'Both shifts' : '${shift!.label} shift',
    jobs.isEmpty ? 'All Jobs' : 'Job numbers ${jobs.values.join(', ')}',
    if (dias.isNotEmpty)
      'Selected DIA ${dias.join(', ')}'
    else if (byDia)
      'All DIA',
  ];

  String get filename {
    String safe(String input) {
      final value = input.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
      return value.length > 60 ? value.substring(0, 60) : value;
    }

    return switch (kind) {
      ReportKind.job =>
        'UKM_Job_${jobs.length == 1 ? safe(jobs.values.single) : 'All'}_Production_Report.pdf',
      ReportKind.shift =>
        'UKM_${shift?.label ?? 'Both'}_Shift_Report_${isoDate(start!)}.pdf',
      ReportKind.range =>
        'UKM_${byDia ? 'DIA' : 'Job'}_Report_${isoDate(start!)}_to_${isoDate(end!)}.pdf',
    };
  }
}

class ReportSection {
  const ReportSection({
    required this.title,
    this.details = const [],
    this.jobId,
    required this.records,
    required this.totalLabel,
    required this.total,
  });

  final String title;
  final String? jobId;
  final List<(String, String)> details;
  final List<List<String>> records;
  final String totalLabel;
  final int total;
}

class ReportLine {
  const ReportLine(
    this.data, {
    required this.day,
    required this.night,
    required this.cumulative,
    required this.yarn,
  });

  final RowData data;
  final int day, night, cumulative;
  final String yarn;

  String get date => data['production_date'] as String;
  String get dia => cellText(data['dia']);
  int get ordered => grams(data['ordered_kg']);
  int get quantity => day + night;
  int get balance => ordered - cumulative;

  List<String> get identityCells => [
    dbDateLabel(date),
    for (final key in [
      'job_number',
      'party',
      'dia',
      'program_position',
      'specification',
    ])
      cellText(data[key]),
  ];
}

class ReportData {
  ReportData(
    this.request,
    RowData payload, {
    required this.generated,
    required this.reference,
    this.machines = const [],
  }) : _jobs = rows(payload['jobs']),
       _programs = rows(payload['programs']),
       _days = rows(payload['days']),
       _entries = rows(payload['entries']);

  final ReportRequest request;
  final List<RowData> _jobs, _programs, _days, _entries, machines;
  final DateTime generated;
  final String reference;

  static const identityHeaders = [
    'Date',
    'Job Number',
    'Party Name',
    'DIA',
    'Program',
    'Design',
  ];

  bool get showDay => request.shift != Shift.night;
  bool get showNight => request.shift != Shift.morning;

  List<String> get columns => [
    ...identityHeaders,
    'Yarn Details',
    'Loop Length',
    'Ordered Quantity (kg)',
    if (showDay) 'Day Shift Production (kg)',
    if (showNight) 'Night Shift Production (kg)',
    'Total Production (kg)',
    'Cumulative Production (kg)',
    'Remaining Balance Quantity (kg)',
    if (request.byDia) 'DIA Period Cumulative (kg)',
  ];

  late final List<ReportLine> production = _production();
  late final sections = _sections();
  late final Map<String, String> jobs = {
    ...request.jobs,
    for (final row in [..._programs, ..._jobs])
      if (row['job_id'] case final String id)
        if (request.jobs.isEmpty || request.jobs.containsKey(id))
          id: cellText(row['job_number']),
  };
  late final Map<Object?, bool> _completed = {
    for (final job in _jobs) job['job_id']: job['completed'] == true,
  };
  late final List<String> dias = request.dias.isNotEmpty
      ? request.dias
      : sortedDias([
          for (final p in _programs) cellText(p['dia']),
          for (final line in production) line.dia,
        ]);

  bool get canExport =>
      (request.byDia && dias.isNotEmpty) ||
      production.isNotEmpty ||
      (request.kind != ReportKind.shift && _programs.isNotEmpty);
  int get period => production.fold(0, (sum, line) => sum + line.quantity);

  String get totalLabel => switch (request.kind) {
    ReportKind.job =>
      request.end != null
          ? 'Total production in selected period'
          : 'Total production for selected jobs',
    ReportKind.shift => switch (request.shift) {
      Shift.morning => 'Total Day Shift Production',
      Shift.night => 'Total Night Shift Production',
      null => 'Total production for selected date',
    },
    ReportKind.range => 'Total production for selected date range',
  };

  Iterable<RowData> jobPrograms(String jobId) =>
      _programs.where((program) => program['job_id'] == jobId);

  Iterable<ReportLine> jobProduction(String jobId) =>
      production.where((line) => line.data['job_id'] == jobId);

  List<String> jobDias(String jobId) => sortedDias([
    for (final program in jobPrograms(jobId)) cellText(program['dia']),
    for (final line in jobProduction(jobId)) line.dia,
  ]);

  List<ReportLine> _production() {
    final start = request.start == null ? null : isoDate(request.start!);
    final end = request.end == null ? null : isoDate(request.end!);
    final selectedDias = request.dias.toSet();
    final yarnByProgram = {
      for (final entry in _entries) entry['program_id']: entry['yarn'],
      for (final program in _programs) program['id']: program['yarn'],
    };
    final shift = request.shift;
    final recorded = shift == null
        ? const <(Object?, Object?)>{}
        : {
            for (final entry in _entries)
              if (entry['shift'] == shift.name)
                (entry['program_id'], entry['production_date']),
          };
    final days =
        _days.where((row) {
          final date = row['production_date'] as String;
          return (start == null || date.compareTo(start) >= 0) &&
              (end == null || date.compareTo(end) <= 0) &&
              (request.jobs.isEmpty ||
                  request.jobs.containsKey(row['job_id'])) &&
              (selectedDias.isEmpty ||
                  selectedDias.contains(row['dia'].toString()));
        }).toList()..sort((a, b) {
          final diaOrder = compareDias(cellText(a['dia']), cellText(b['dia']));
          if (diaOrder != 0) return diaOrder;
          for (final field in ['production_date', 'party', 'job_number']) {
            final order = cellText(a[field]).compareTo(cellText(b[field]));
            if (order != 0) return order;
          }
          final position = (a['program_position'] as num? ?? 0).compareTo(
            b['program_position'] as num? ?? 0,
          );
          return position != 0
              ? position
              : cellText(a['program_id']).compareTo(cellText(b['program_id']));
        });

    final lines = <ReportLine>[];
    for (final row in days) {
      final day = showDay ? grams(row['morning_kg']) : 0;
      final night = showNight ? grams(row['night_kg']) : 0;
      if (shift != null &&
          day + night == 0 &&
          !recorded.contains((row['program_id'], row['production_date']))) {
        continue;
      }
      // The RPC returns end-of-day history, so remove Night output for a Day report.
      final cumulative =
          grams(row['cumulative_kg']) -
          (shift == Shift.morning ? grams(row['night_kg']) : 0);
      lines.add(
        ReportLine(
          row,
          day: day,
          night: night,
          cumulative: cumulative,
          yarn: cellText(row['yarn'] ?? yarnByProgram[row['program_id']]),
        ),
      );
    }
    return lines;
  }

  List<ReportSection> _sections() {
    if (request.kind == ReportKind.job) {
      return [
        for (final jobId in jobs.keys)
          for (final dia in jobDias(jobId))
            _section(
              'DIA $dia',
              jobProduction(jobId).where((line) => line.dia == dia),
              jobId: jobId,
              totalLabel: 'DIA production total',
            ),
      ];
    }
    if (request.byDia) {
      return [
        for (final dia in dias)
          _section(
            'DIA $dia',
            production.where((line) => line.dia == dia),
            totalLabel: 'DIA production total',
            details: (_) {
              final labels =
                  machines
                      .where((machine) => machineDiaValue(machine) == dia)
                      .map(
                        (machine) =>
                            cellText(machine['name'] ?? machine['number']),
                      )
                      .toSet()
                      .toList()
                    ..sort();
              return [
                if (labels.isNotEmpty)
                  ('Registered machines', labels.join(', ')),
              ];
            },
          ),
      ];
    }
    if (request.kind == ReportKind.range) {
      return [
        for (final job in jobs.entries)
          _section(
            'Job ${job.value}',
            jobProduction(job.key),
            totalLabel: 'Job production total',
            details: (total) => jobDetails(job.key, total),
          ),
      ];
    }
    return [
      _section('Date-wise production (kg)', production, totalLabel: totalLabel),
    ];
  }

  List<(String, String)> jobDetails(String jobId, int total) {
    final programs = jobPrograms(jobId);
    final first = programs.firstOrNull;
    if (first == null) return const [];
    final ordered = programs.fold(
      0,
      (sum, row) => sum + grams(row['ordered_kg']),
    );
    final balance = programs.fold(
      0,
      (sum, row) => sum + grams(row['balance_kg']),
    );
    final end = request.end;
    return [
      ('Job Number', cellText(first['job_number'])),
      ('Job Entry Date', dbDateLabel(first['job_date'])),
      ('Party Name', cellText(first['party'])),
      ('Yarn Details', cellText(first['yarn'])),
      ('DIA', jobDias(jobId).join(', ')),
      (
        'Design',
        programs
            .map((row) => cellText(row['specification']))
            .toSet()
            .join(', '),
      ),
      (
        'Loop Length',
        programs.map((row) => cellText(row['loop_length'])).toSet().join(', '),
      ),
      ('Ordered Quantity', '${kg(ordered)} kg'),
      (
        end == null
            ? 'Total Produced Quantity'
            : 'Production in selected period',
        '${kg(total)} kg',
      ),
      (
        end == null ? 'Remaining Balance' : 'Balance as of ${prettyDate(end)}',
        '${kg(balance)} kg',
      ),
      if (end != null)
        (
          'Cumulative Production as of ${prettyDate(end)}',
          '${kg(ordered - balance)} kg',
        ),
      if (request.kind == ReportKind.job)
        (
          end == null
              ? 'Job Completion Status'
              : 'Job Completion as of ${prettyDate(end)}',
          (_completed[jobId] ?? programs.every((p) => p['completed'] == true))
              ? 'Completed'
              : 'Pending',
        ),
    ];
  }

  ReportSection _section(
    String title,
    Iterable<ReportLine> lines, {
    required String totalLabel,
    String? jobId,
    List<(String, String)> Function(int)? details,
  }) {
    var total = 0;
    final records = <List<String>>[];
    for (final line in lines) {
      total += line.quantity;
      records.add([
        ...line.identityCells,
        line.yarn,
        cellText(line.data['loop_length']),
        kg(line.ordered),
        if (showDay) kg(line.day),
        if (showNight) kg(line.night),
        kg(line.quantity),
        kg(line.cumulative),
        kg(line.balance),
        if (request.byDia) kg(total),
      ]);
    }
    return ReportSection(
      title: title,
      jobId: jobId,
      details: details?.call(total) ?? const [],
      records: records,
      totalLabel: totalLabel,
      total: total,
    );
  }
}
