import 'package:intl/intl.dart';

const companyName = 'Unique Knitting Mills';
const logoAsset = 'assets/images/company_logo.jpg';
const designs = [
  'Single Jersey',
  'Loop Knit',
  'Airtex',
  '4-Track Design',
  'Single Rib',
  'Lycra Rib',
  'Derby Rib',
  'Lycra Derby',
];
typedef RowData = Map<String, dynamic>;

String? machineDiaValue(RowData? machine) =>
    machine?['dia_label'] as String? ?? machine?['dia']?.toString();

final _diaParts = RegExp(r'[0-9]+|[^0-9]+');
final _ribMarker = RegExp(
  r'\brib\b|^rib(?=\d)|(\d[a-z]?)rib(?:\b|(?=[a-z]))',
  caseSensitive: false,
);
final _diaSeparators = RegExp(r'[\s/_-]+');

bool isRibMachine(RowData machine) =>
    _ribMarker.hasMatch(machineDiaValue(machine) ?? '') ||
    _ribMarker.hasMatch(cellText(machine['type']));

// A shared label remains normal if it is also registered on a normal machine.
// Individual machine rows still sort by their own registrations.
Set<String> registeredRibDias(Iterable<RowData> machines) {
  final rib = <String>{};
  final normal = <String>{};
  for (final machine in machines) {
    final dia = machineDiaValue(machine);
    if (dia != null) (isRibMachine(machine) ? rib : normal).add(dia);
  }
  return rib.difference(normal);
}

int compareDias(
  String? a,
  String? b, {
  Set<String> ribDias = const {},
  bool? aIsRib,
  bool? bIsRib,
}) {
  if (a == null) return b == null ? 0 : 1;
  if (b == null) return -1;
  final ribLeft = aIsRib ?? (_ribMarker.hasMatch(a) || ribDias.contains(a));
  final ribRight = bIsRib ?? (_ribMarker.hasMatch(b) || ribDias.contains(b));
  if (ribLeft != ribRight) return ribLeft ? 1 : -1;
  String key(String dia) => dia
      .toLowerCase()
      .replaceAllMapped(_ribMarker, (match) => match[1] ?? '')
      .replaceAll(_diaSeparators, '');
  final left = _diaParts.allMatches(key(a)).iterator;
  final right = _diaParts.allMatches(key(b)).iterator;
  while (left.moveNext()) {
    if (!right.moveNext()) return 1;
    final x = left.current[0]!;
    final y = right.current[0]!;
    final nx = BigInt.tryParse(x);
    final ny = BigInt.tryParse(y);
    final order = nx != null && ny != null ? nx.compareTo(ny) : x.compareTo(y);
    if (order != 0) return order;
  }
  return right.moveNext() ? -1 : a.compareTo(b);
}

List<String> sortedDias(
  Iterable<String> values, {
  Set<String> ribDias = const {},
}) =>
    values.toSet().toList()
      ..sort((a, b) => compareDias(a, b, ribDias: ribDias));

int compareMachineDias(RowData a, RowData b) {
  final dia = compareDias(
    machineDiaValue(a),
    machineDiaValue(b),
    aIsRib: isRibMachine(a),
    bIsRib: isRibMachine(b),
  );
  if (dia != 0) return dia;
  final name = cellText(a['name']).compareTo(cellText(b['name']));
  return name != 0
      ? name
      : (a['id'] as int? ?? 0).compareTo(b['id'] as int? ?? 0);
}

int compareProgramDias(RowData a, RowData b, {Set<String> ribDias = const {}}) {
  final dia = compareDias(
    a['dia']?.toString(),
    b['dia']?.toString(),
    ribDias: ribDias,
  );
  if (dia != 0) return dia;
  return (a['position'] as num? ?? 0).compareTo(b['position'] as num? ?? 0);
}

String machineDiaLabel(RowData machine) {
  final dia = machineDiaValue(machine);
  return dia == null ? 'DIA not set' : 'DIA $dia';
}

enum StaffRole {
  admin('Admin'),
  manager('Manager'),
  operator('Operator');

  const StaffRole(this.label);
  final String label;
}

enum Shift {
  morning('Day'),
  night('Night');

  const Shift(this.label);
  final String label;
}

enum Module {
  machines('Machine Running Status'),
  schedule('Machine Schedule'),
  jobs('Job Entry'),
  production('Production Entry'),
  reports('Reports'),
  operators('Operator Management'),
  profile('Profile');

  const Module(this.label);
  final String label;

  bool availableTo(StaffRole role) => switch (role) {
    StaffRole.operator => this == profile,
    StaffRole.manager => true,
    StaffRole.admin => this != production,
  };

  String titleFor(StaffRole role) => switch ((this, role)) {
    (jobs, StaffRole.admin) => 'Job Monitoring',
    (operators, StaffRole.admin) => 'Operator Details',
    _ => label,
  };
}

class Staff {
  const Staff(this.name, this.role, {this.passwordChangeRequired = false});
  final String name;
  final StaffRole role;
  final bool passwordChangeRequired;

  factory Staff.fromRow(RowData row) => Staff(
    row['full_name'] as String,
    StaffRole.values.byName(row['role']),
    passwordChangeRequired: row['password_change_required'] == true,
  );
}

// Asia/Kolkata currently observes UTC+05:30 year-round.
DateTime indiaTime(DateTime instant) =>
    instant.toUtc().add(const Duration(hours: 5, minutes: 30));

DateTime plainDate(DateTime time) => DateTime(time.year, time.month, time.day);
DateTime indiaToday() => plainDate(indiaTime(DateTime.now()));
String isoDate(DateTime date) => DateFormat('yyyy-MM-dd').format(date);
String prettyDate(DateTime date) => DateFormat('dd MMM yyyy').format(date);
String dbDateLabel(Object? date) =>
    date == null ? '—' : prettyDate(DateTime.parse('$date'));
String dbTimeLabel(Object? time) => time == null
    ? '—'
    : '${DateFormat('dd MMM yyyy, h:mm a').format(indiaTime(DateTime.parse('$time')))} IST';

class ShiftWindow {
  const ShiftWindow(this.date, this.shift);
  final DateTime date;
  final Shift shift;

  factory ShiftWindow.at(DateTime instant) {
    final local = indiaTime(instant);
    final minutes = local.hour * 60 + local.minute;
    final day = plainDate(local);
    if (minutes < 510) {
      return ShiftWindow(
        DateTime(day.year, day.month, day.day - 1),
        Shift.night,
      );
    }
    return ShiftWindow(day, minutes < 1230 ? Shift.morning : Shift.night);
  }
}

// Integer grams preserve exact three-decimal kilogram calculations.
int? parseGrams(Object? value) {
  final text = value?.toString().trim() ?? '';
  final parts = RegExp(r'^(-?)(\d{1,12})(?:\.(\d{1,3}))?$').firstMatch(text);
  if (parts == null) return null;
  final grams =
      int.parse(parts[2]!) * 1000 +
      int.parse((parts[3] ?? '').padRight(3, '0'));
  return parts[1] == '-' ? -grams : grams;
}

int grams(Object? value) => parseGrams(value) ?? 0;

String kg(int grams) {
  final absolute = grams.abs();
  final integer = absolute ~/ 1000;
  final fraction = (absolute % 1000)
      .toString()
      .padLeft(3, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  return '${grams.isNegative ? '-' : ''}$integer${fraction.isEmpty ? '' : '.$fraction'}';
}

class ProgramProduction {
  const ProgramProduction(this.ordered, this.actual);

  final int ordered;
  final int actual;

  // Thresholds are in tenths of a gram so a three-decimal order keeps its
  // exact 90% and 110% quantities.
  String get minimumKg => _thresholdKg(ordered * 9);
  String get maximumKg => _thresholdKg(ordered * 11);
  bool get eligible => ordered > 0 && actual * 10 >= ordered * 9;
  bool get aboveTolerance => ordered > 0 && actual * 10 > ordered * 11;
  int get additionalToComplete => _positive((ordered * 9 + 9) ~/ 10 - actual);
  int get shortage => _positive(ordered - actual);
  int get excess => _positive(actual - ordered);
  double get fraction => ordered == 0 ? 0 : actual / ordered;
  String get percentage => percentageOf(actual);

  String percentageOf(int grams) => ordered == 0
      ? '0%'
      : '${(grams * 100 / ordered).toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '')}%';

  static int _positive(int value) => value > 0 ? value : 0;

  static String _thresholdKg(int tenths) {
    final fraction = (tenths % 10000).toString().padLeft(4, '0');
    final digits = fraction.replaceFirst(RegExp(r'0+$'), '');
    return '${tenths ~/ 10000}${digits.isEmpty ? '' : '.$digits'}';
  }
}

String percent(int produced, int ordered) =>
    ordered == 0 ? '0%' : '${(produced * 100 / ordered).toStringAsFixed(1)}%';

String cellText(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? '—' : text;
}

List<RowData> rows(Object? data) => (data as List? ?? const []).cast<RowData>();
RowData? related(RowData row, String key) => row[key] as RowData?;
