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
    this.showShiftBreakdown = false,
  }) : jobs = Map.unmodifiable(jobs),
       dias = List.unmodifiable(sortedDias(dias));

  final ReportKind kind;
  final DateTime? start, end;
  final Shift? shift;
  final Map<String, String> jobs;
  final List<String> dias;
  final bool showShiftBreakdown;

  bool get byDia => dias.isNotEmpty;
  bool get splitShifts =>
      kind == ReportKind.shift && shift == null && showShiftBreakdown;
  String get title => byDia ? 'DIA-wise Production Report' : kind.title;

  List<String> get filterLines => [
    if (kind == ReportKind.range)
      'From ${prettyDate(start!)} to ${prettyDate(end!)}'
    else if (start != null)
      prettyDate(start!),
    if (kind == ReportKind.shift)
      shift == null ? 'Both shifts' : '${shift!.label} shift',
    if (jobs.isNotEmpty) 'Job numbers ${jobs.values.join(', ')}',
    if (byDia) 'Selected DIA ${dias.join(', ')}',
  ];

  String get filename {
    String safe(String input) {
      final value = input.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
      return value.length > 60 ? value.substring(0, 60) : value;
    }

    return switch (kind) {
      ReportKind.job =>
        'UKM_Job_${safe(jobs.values.single)}_Production_Report.pdf',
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
    required this.records,
    required this.totalLabel,
    required this.total,
  });

  final String title;
  final List<(String, String)> details;
  final List<List<String>> records;
  final String totalLabel;
  final int total;
}

class ReportData {
  ReportData(
    this.request,
    RowData payload, {
    required this.generated,
    required this.reference,
    this.machines = const [],
  }) : _programs = rows(payload['programs']),
       _days = rows(payload['days']),
       _entries = rows(payload['entries']);

  final ReportRequest request;
  final List<RowData> _programs, _days, _entries, machines;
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

  List<String> get columns => [
    ...identityHeaders,
    if (request.showShiftBreakdown) ...[
      'Day Shift (kg)',
      'Night Shift (kg)',
      'Total Production (kg)',
    ] else
      'Production Quantity (kg)',
    'Cumulative Production (kg)',
    'Remaining Balance Quantity (kg)',
    if (request.byDia) 'DIA Period Cumulative (kg)',
  ];

  late final _start = request.start == null ? null : isoDate(request.start!);
  late final _end = request.end == null ? null : isoDate(request.end!);

  late final _recordedShifts = {
    for (final entry in _entries)
      (entry['program_id'], entry['production_date'], entry['shift']),
  };

  late final _periodDays =
      _days.where((row) {
        final date = row['production_date'] as String;
        final start = _start;
        final end = _end;
        return (start == null || date.compareTo(start) >= 0) &&
            (end == null || date.compareTo(end) <= 0) &&
            (request.jobs.isEmpty || request.jobs.containsKey(row['job_id'])) &&
            (!request.byDia || request.dias.contains(row['dia'].toString()));
      }).toList()..sort((a, b) {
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

  late final sections = _sections();

  bool get hasData => sections.any(
    (section) =>
        section.records.isNotEmpty ||
        (request.jobs.isNotEmpty && section.details.isNotEmpty),
  );
  int get period => sections.fold(0, (sum, section) => sum + section.total);
  int get recordCount =>
      sections.fold(0, (sum, section) => sum + section.records.length);

  String get totalLabel => switch (request.kind) {
    ReportKind.job => 'Total production for selected job',
    ReportKind.shift => switch (request.shift) {
      Shift.morning => 'Total Day Shift Production',
      Shift.night => 'Total Night Shift Production',
      null => 'Total production for selected date',
    },
    ReportKind.range => 'Total production for selected date range',
  };

  List<ReportSection> _sections() {
    if (request.jobs.isNotEmpty) {
      return [
        for (final job in request.jobs.entries)
          _section(
            'Job ${job.value}',
            _periodDays.where((row) => row['job_id'] == job.key),
            totalLabel: 'Job production total',
            details: (total) => _jobDetails(job.key, total),
          ),
      ];
    }
    if (request.byDia) {
      return [
        for (final dia in request.dias)
          _section(
            'DIA $dia',
            _periodDays.where((row) => row['dia'].toString() == dia),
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
    if (request.splitShifts) {
      return [
        for (final shift in Shift.values)
          _section(
            '${shift.label} Shift Production',
            _periodDays,
            shift: shift,
            totalLabel: 'Total ${shift.label} Shift Production',
          ),
      ];
    }
    return [
      _section(
        'Date-wise production (kg)',
        _periodDays,
        shift: request.shift,
        totalLabel: totalLabel,
      ),
    ];
  }

  List<(String, String)> _jobDetails(String jobId, int total) {
    final programs = _programs.where((program) => program['job_id'] == jobId);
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
      (
        'DIA',
        sortedDias(programs.map((row) => cellText(row['dia']))).join(', '),
      ),
      (
        'Design',
        programs
            .map((row) => cellText(row['specification']))
            .toSet()
            .join(', '),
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
      if (request.kind == ReportKind.job)
        (
          'Job Completion Status',
          programs.every((p) => p['completed'] == true)
              ? 'Completed'
              : 'Pending',
        ),
    ];
  }

  ReportSection _section(
    String title,
    Iterable<RowData> days, {
    Shift? shift,
    required String totalLabel,
    List<(String, String)> Function(int)? details,
  }) {
    var total = 0;
    final records = <List<String>>[];
    for (final row in days) {
      final day = grams(row['morning_kg']);
      final night = grams(row['night_kg']);
      final quantity = switch (shift) {
        Shift.morning => day,
        Shift.night => night,
        null => day + night,
      };
      if (shift != null &&
          quantity == 0 &&
          !_recordedShifts.contains((
            row['program_id'],
            row['production_date'],
            shift.name,
          ))) {
        continue;
      }
      total += quantity;
      // The RPC returns end-of-day history. Day ends before the same date's night shift.
      final cumulative =
          grams(row['cumulative_kg']) - (shift == Shift.morning ? night : 0);
      records.add([
        dbDateLabel(row['production_date']),
        for (final key in [
          'job_number',
          'party',
          'dia',
          'program_position',
          'specification',
        ])
          cellText(row[key]),
        if (request.showShiftBreakdown) ...[
          shift == Shift.night ? cellText(null) : kg(day),
          shift == Shift.morning ? cellText(null) : kg(night),
        ],
        kg(quantity),
        kg(cumulative),
        kg(grams(row['ordered_kg']) - cumulative),
        if (request.byDia) kg(total),
      ]);
    }
    return ReportSection(
      title: title,
      details: details?.call(total) ?? const [],
      records: records,
      totalLabel: totalLabel,
      total: total,
    );
  }
}
