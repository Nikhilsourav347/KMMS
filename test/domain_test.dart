import 'package:flutter_test/flutter_test.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/core/auth.dart';

void main() {
  group('Asia/Kolkata shift windows', () {
    void check(String instant, String date, Shift shift) {
      final window = ShiftWindow.at(DateTime.parse(instant));
      expect(isoDate(window.date), date);
      expect(window.shift, shift);
    }

    test('night shift belongs to its starting date across midnight', () {
      check('2026-11-24T18:30:00Z', '2026-11-24', Shift.night);
      check('2026-11-25T02:59:59Z', '2026-11-24', Shift.night);
    });

    test('08:30 and 20:30 IST are exact cutoffs', () {
      check('2026-11-25T03:00:00Z', '2026-11-25', Shift.morning);
      check('2026-11-25T14:59:59Z', '2026-11-25', Shift.morning);
      check('2026-11-25T15:00:00Z', '2026-11-25', Shift.night);
    });
  });

  test('calculations use exact grams and format fractional kilograms', () {
    final ordered = grams('500.001');
    final produced = grams('200.001') + grams('100');
    expect(kg(produced), '300.001');
    expect(kg(ordered - produced), '200');
    expect(percent(produced, ordered), '60.0%');
    expect(kg(-grams('0.125')), '-0.125');
    expect(parseGrams('0.0001'), isNull);
    expect(parseGrams('1e2'), isNull);
  });

  test('program tolerance handles both boundaries and fractional grams', () {
    for (final (actual, eligible, shortage, excess, aboveTolerance) in [
      (1300, false, 300, 0, false),
      (1439, false, 161, 0, false),
      (1440, true, 160, 0, false),
      (1500, true, 100, 0, false),
      (1550, true, 50, 0, false),
      (1600, true, 0, 0, false),
      (1650, true, 0, 50, false),
      (1760, true, 0, 160, false),
      (1800, true, 0, 200, true),
    ]) {
      final production = ProgramProduction(grams(1600), grams(actual));
      expect(production.minimumKg, '1440');
      expect(production.maximumKg, '1760');
      expect(production.eligible, eligible);
      expect(production.shortage, grams(shortage));
      expect(production.excess, grams(excess));
      expect(production.aboveTolerance, aboveTolerance);
    }
    final short = ProgramProduction(grams(1600), grams(1550));
    expect(short.percentageOf(short.shortage), '3.125%');
    expect(
      ProgramProduction(grams(1600), grams(1400)).additionalToComplete,
      grams(40),
    );
    final decimal = ProgramProduction(grams('1600.001'), grams(1440));
    expect(decimal.minimumKg, '1440.0009');
    expect(decimal.maximumKg, '1760.0011');
    expect(decimal.eligible, isFalse);
    expect(decimal.additionalToComplete, 1);
    expect(
      ProgramProduction(decimal.ordered, decimal.actual + 1).eligible,
      isTrue,
    );
  });

  test('DIA identifiers sort by number and then suffix', () {
    expect(
      sortedDias([
        '32B',
        '28A',
        '32A',
        '28B',
        '9',
        '32',
        '28',
        '28A',
        '26',
        '30',
        '36',
        '34',
      ]),
      ['9', '26', '28', '28A', '28B', '30', '32', '32A', '32B', '34', '36'],
    );
  });

  test('RIB registrations sort after every normal DIA', () {
    final machines = <RowData>[
      {'dia': '26', 'type': 'Single Rib'},
      {'dia': '28A RIB'},
      {'dia': '28RIB'},
      {'dia': '32A-RIB'},
      {'dia': '32', 'type': 'Single Rib'},
      {'dia': '32', 'type': 'Single Jersey'},
      {'dia': '24', 'type': 'Single Jersey'},
      {'dia': '28A', 'type': 'Single Jersey'},
      {'dia': '28', 'type': 'Single Jersey'},
      {'dia': '36', 'type': 'Single Jersey'},
    ];
    final ribs = registeredRibDias(machines);
    expect(sortedDias(machines.map(machineDiaValue).nonNulls, ribDias: ribs), [
      '24',
      '28',
      '28A',
      '32',
      '36',
      '26',
      '28RIB',
      '28A RIB',
      '32A-RIB',
    ]);
    machines.sort(compareMachineDias);
    expect(machines[3]['type'], 'Single Jersey');
    expect(machines[8]['type'], 'Single Rib');
    expect(compareDias('24', '100'), lessThan(0));
    expect(compareDias('RIB24', '100'), greaterThan(0));
    expect(
      compareProgramDias(
        {'dia': '24', 'specification': 'Rib'},
        {'dia': '36', 'specification': 'Single Jersey'},
      ),
      lessThan(0),
    );
  });

  test('each role receives its required module set', () {
    expect(StaffRole.values, [
      StaffRole.admin,
      StaffRole.manager,
      StaffRole.operator,
    ]);
    expect(
      Module.values.where((m) => m.availableTo(StaffRole.manager)),
      Module.values,
    );
    expect(Module.values.where((m) => m.availableTo(StaffRole.admin)), [
      Module.machines,
      Module.schedule,
      Module.jobs,
      Module.reports,
      Module.operators,
      Module.profile,
    ]);
    expect(Module.values.where((m) => m.availableTo(StaffRole.operator)), [
      Module.profile,
    ]);
    expect(Module.operators.titleFor(StaffRole.admin), 'Operator Details');
    expect(Module.operators.titleFor(StaffRole.manager), 'Operator Management');
  });

  test(
    'operator mobile login normalizes only digits without a personal email',
    () {
      expect(operatorLogin('+91 98765-43210'), '919876543210');
      expect(
        operatorEmail('+91 98765-43210'),
        '919876543210@operators.kmms.invalid',
      );
      expect(validOperatorLogin('123'), isFalse);
      expect(validOperatorLogin('9876543210'), isTrue);
      expect(validOperatorLogin('1234567890123456'), isFalse);
    },
  );
}
