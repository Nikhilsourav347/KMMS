import '../../core/domain.dart';

enum ReportKind {
  job('Job-wise Report'),
  shift('Date & Shift-wise Report');

  const ReportKind(this.label);
  final String label;
}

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
  bool get showDay => shift != Shift.night;
  bool get showNight => shift != Shift.morning;
  String get title => kind.label;
  String? get productionPeriod => switch (start) {
    final date? when isRange => '${prettyDate(date)} to ${prettyDate(end!)}',
    final date? => prettyDate(date),
    null => null,
  };

  String get jobDateLabel =>
      'Production Date · ${productionPeriod ?? 'All Dates'}';

  List<String> filterLines({bool includeJobDate = true}) => [
    if (!isShift && includeJobDate) jobDateLabel,
    if (partyName case final name?) 'Party · $name',
    if (isShift) ...[
      if (productionPeriod case final period?) 'Production period · $period',
      shift == null ? 'Both shifts' : '${shift!.label} shift',
    ] else ...[
      jobNumber ?? 'All Jobs',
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
        'DIA_${shift?.label ?? 'Both'}_${isoDate(start!)}'
            '${isRange ? '_to_${isoDate(end!)}' : ''}',
    };
    final safe = scope.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
    return 'UKM_${safe.length > 96 ? safe.substring(0, 96) : safe}_Report.pdf';
  }
}

class ReportProgram {
  const ReportProgram(this.data);
  final RowData data;

  String get id => data['id'] as String;
  String get jobId => data['job_id'] as String;
  String get dia => cellText(data['dia']);
  String get position => cellText(data['position']);
  String get design => cellText(data['specification']);
  String get loop => cellText(data['loop_length']);
  int get ordered => grams(data['ordered_kg']);
  int get produced => grams(data['produced_kg']);
  int get balance => ordered - produced;
  String get label => 'Program $position';
}

class ReportLine {
  const ReportLine(this.data, this.program, this.job, this.request);

  final RowData data;
  final ReportProgram program;
  final RowData job;
  final ReportRequest request;

  String get date => data['production_date'] as String;
  String get jobNumber => cellText(job['job_number']);
  String get party => cellText(job['party']);
  int get day => request.showDay ? grams(data['morning_kg']) : 0;
  int get night => request.showNight ? grams(data['night_kg']) : 0;
  int get quantity => day + night;
  int get cumulative => grams(data['cumulative_kg']);
  int get balance => program.ordered - cumulative;

  List<String> get screenCells => [
    dbDateLabel(date),
    jobNumber,
    party,
    program.position,
    program.design,
    program.loop,
    kg(program.ordered),
    if (request.showDay) kg(day),
    if (request.showNight) kg(night),
    kg(quantity),
    kg(cumulative),
    kg(balance),
  ];
}

class ReportSection {
  ReportSection(this.dia, this.programs, this.lines);
  final String dia;
  final List<ReportProgram> programs;
  final List<ReportLine> lines;

  String get title => 'DIA $dia';
  List<String> get designs => programs.map((p) => p.design).toSet().toList();
  int get total => lines.fold(0, (sum, line) => sum + line.quantity);
  late final List<List<String>> records = lines
      .map((line) => line.screenCells)
      .toList();
}

class ReportJob {
  const ReportJob(this.data, this.sections);
  final RowData data;
  final List<ReportSection> sections;
  String get number => cellText(data['job_number']);
  String get party => cellText(data['party']);
  int get total => sections.fold(0, (sum, section) => sum + section.total);

  List<(String, String)> details({
    bool screen = false,
    ReportSection? section,
  }) {
    final displayed = section == null ? sections : [section];
    final programs = displayed.expand((item) => item.programs).toList();
    final ordered = programs.fold(0, (sum, p) => sum + p.ordered);
    final cumulative = programs.fold(0, (sum, p) => sum + p.produced);
    final production = section?.total ?? total;
    return [
      ('Job Number', number),
      ('Job Entry Date', dbDateLabel(data['job_date'])),
      ('Party Name', party),
      ('Yarn Details', cellText(data['yarn'])),
      ('DIA', displayed.map((item) => item.dia).join(', ')),
      ('Ordered Quantity', '${kg(ordered)} kg'),
      ('Total Produced Quantity', '${kg(production)} kg'),
      if (screen) ('Cumulative Production', '${kg(cumulative)} kg'),
      ('Remaining Balance', '${kg(ordered - cumulative)} kg'),
      if (screen)
        (
          'Current Job Status',
          data['archived_at'] != null
              ? (data['completed'] == true
                    ? 'Archived (completed)'
                    : 'Archived')
              : data['completed'] == true
              ? 'Completed'
              : 'Pending',
        ),
    ];
  }
}

class ReportData {
  ReportData(
    this.request,
    RowData payload, {
    required this.generated,
    this.machines = const [],
  }) : _jobs = rows(payload['jobs']),
       _programs = rows(payload['programs']),
       _days = rows(payload['days']);

  final ReportRequest request;
  final List<RowData> _jobs, _programs, _days, machines;
  final DateTime generated;

  late final Set<String> _ribDias = registeredRibDias(machines);
  late final Map<String, RowData> _jobsById = {
    for (final job in _jobs) job['id'] as String: job,
  };
  late final Map<String, ReportProgram> _programsById = {
    for (final row in _programs) row['id'] as String: ReportProgram(row),
  };
  late final List<ReportLine> production = [
    for (final day in _days)
      if (_programsById[day['program_id']] case final program?)
        ReportLine(day, program, _jobsById[program.jobId]!, request),
  ]..sort(_compareLines);
  late final ({int day, int night}) shiftTotals = production.fold(
    (day: 0, night: 0),
    (totals, line) =>
        (day: totals.day + line.day, night: totals.night + line.night),
  );
  int get period => shiftTotals.day + shiftTotals.night;
  late final List<ReportJob> jobs = _reportJobs();
  late final List<ReportSection> diaSections = _diaSections();

  bool get canExport =>
      request.isShift ? diaSections.isNotEmpty : jobs.isNotEmpty;

  List<String> get columns => [
    'Date',
    'Job Number',
    'Party Name',
    'Program',
    'Design',
    'Loop Length',
    'Ordered Quantity (kg)',
    if (request.showDay) 'Day Shift Production (kg)',
    if (request.showNight) 'Night Shift Production (kg)',
    'Total Production (kg)',
    'Cumulative Production (kg)',
    'Remaining Balance (kg)',
  ];

  int _compareLines(ReportLine a, ReportLine b) {
    final date = a.date.compareTo(b.date);
    if (date != 0) return date;
    final job = a.jobNumber.compareTo(b.jobNumber);
    if (job != 0) return job;
    return compareProgramDias(
      a.program.data,
      b.program.data,
      ribDias: _ribDias,
    );
  }

  List<ReportJob> _reportJobs() {
    final programsByJob = <String, Map<String, List<ReportProgram>>>{};
    final matching = {for (final line in production) line.program.id};
    for (final program in _programsById.values) {
      if (request.isShift && !matching.contains(program.id)) {
        continue;
      }
      final byDia = programsByJob[program.jobId] ??= {};
      (byDia[program.dia] ??= []).add(program);
    }
    final linesByJob = <String, Map<String, List<ReportLine>>>{};
    for (final line in production) {
      final byDia = linesByJob[line.program.jobId] ??= {};
      (byDia[line.program.dia] ??= []).add(line);
    }
    return [
      for (final MapEntry(key: id, value: job) in _jobsById.entries)
        if (programsByJob[id] case final programs?)
          ReportJob(job, [
            for (final dia in sortedDias(programs.keys, ribDias: _ribDias))
              ReportSection(
                dia,
                programs[dia]!,
                linesByJob[id]?[dia] ?? const [],
              ),
          ]),
    ];
  }

  List<ReportSection> _diaSections() {
    final programs = <String, List<ReportProgram>>{};
    final lines = <String, List<ReportLine>>{};
    for (final job in jobs) {
      for (final section in job.sections) {
        (programs[section.dia] ??= []).addAll(section.programs);
      }
    }
    for (final line in production) {
      (lines[line.program.dia] ??= []).add(line);
    }
    final dias = programs.isEmpty && request.isRange
        ? machines.map(machineDiaValue).nonNulls
        : programs.keys;
    return [
      for (final dia in sortedDias(dias, ribDias: _ribDias))
        ReportSection(dia, programs[dia] ?? const [], lines[dia] ?? const []),
    ];
  }
}
