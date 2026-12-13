import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/core/auth.dart';
import 'package:ukm/core/repository.dart';
import 'package:ukm/core/theme.dart';
import 'package:ukm/core/widgets.dart';
import 'package:ukm/features/operators/operators.dart';

import '../tool/operator_preview_backend.dart';

void main() {
  late LocalOperatorPreview store;
  late RowData credentials;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = await LocalOperatorPreview.open(watch: false);
    await store.auth.signIn(
      'manager@example.invalid',
      'LocalManager!2026',
      role: StaffRole.manager,
    );
    credentials = await store.createOperator(
      name: 'Session Operator',
      phone: '9876543210',
    );
  });
  tearDown(() => store.close());
  Future<void> operator() async {
    await store.auth.signIn(
      credentials['login'] as String,
      credentials['password'] as String,
      role: StaffRole.operator,
    );
    if (store.auth.currentStaff!.passwordChangeRequired) {
      await store.auth.changePassword(
        credentials['password'] as String,
        'SessionOperator!2026',
      );
      credentials['password'] = 'SessionOperator!2026';
    }
  }

  Future<void> show(WidgetTester tester, Widget screen) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 960);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [millDataProvider.overrideWithValue(store)],
        child: MaterialApp(
          theme: millTheme(Brightness.light),
          home: Scaffold(body: screen),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  Future<void> chooseTime(
    WidgetTester tester,
    String key,
    TimeOfDay time,
  ) async {
    final target = find.byKey(ValueKey(key));
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(TimePickerDialog))).pop(time);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Manager can edit IST start and schedule a required overnight end',
    (tester) async {
      await show(
        tester,
        const OperatorManagementScreen(role: StaffRole.manager),
      );
      final tomorrow = indiaToday().add(const Duration(days: 1));
      tester
          .widget<DateField>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is DateField && widget.label == 'Production Date',
            ),
          )
          .onChanged!(tomorrow);
      await tester.pumpAndSettle();
      await tap(tester, 'Night');
      final startText = find.textContaining('Start Time ·');
      expect(startText, findsOneWidget);
      expect(find.text('End Time · Required'), findsOneWidget);
      await tap(tester, 'Select Operator');
      await tap(tester, 'Session Operator');
      await tap(tester, 'Select Machine / DIA');
      await tap(tester, 'DIA 26 · Machine 01');
      await tap(tester, 'Select Job Number');
      await tap(
        tester,
        '368 · ARK Garments (sample) · Program 1 · Single Jersey',
      );
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Assign Machine & Job'),
            )
            .onPressed,
        isNull,
      );
      await chooseTime(
        tester,
        'assignment-start-time',
        const TimeOfDay(hour: 23, minute: 30),
      );
      await chooseTime(
        tester,
        'assignment-end-time',
        const TimeOfDay(hour: 2, minute: 0),
      );
      expect(find.textContaining('11:30 PM'), findsOneWidget);
      expect(find.textContaining('2:00 AM'), findsOneWidget);
      await tap(tester, 'Assign Machine & Job');
      final assignment = rows(
        (await store.operatorWorkspace())['assignments'],
      ).single;
      final first = DateTime.parse(assignment['scheduled_start'] as String),
          last = DateTime.parse(assignment['scheduled_end'] as String);
      expect(last.difference(first), const Duration(hours: 2, minutes: 30));
      expect(
        indiaTime(last).day,
        indiaTime(first.add(const Duration(days: 1))).day,
      );
      expect(assignment['active'], isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
  test(
    'manual ending submits only unsent rolls, preserves their time, and never approves',
    () async {
      final now = DateTime.now().toUtc();
      await store.assignOperator(
        operatorId: credentials['operator_id'] as String,
        machineId: 1,
        programId: 'local-program-26',
        date: indiaToday(),
        shift: Shift.morning,
        startsAt: now.subtract(const Duration(minutes: 1)),
        endsAt: now.add(const Duration(hours: 1)),
      );
      final id =
          rows((await store.operatorWorkspace())['assignments']).single['id']
              as String;
      await operator();
      await store.saveRoll(assignmentId: id, weightGrams: 25500);
      var roll = rows((await store.operatorWorkspace())['rolls']).single;
      final created = roll['created_at'];
      await store.saveRoll(
        assignmentId: id,
        existing: roll,
        weightGrams: 26000,
      );
      roll = rows((await store.operatorWorkspace())['rolls']).single;
      expect(roll['created_at'], created);
      await store.submitRolls(id);
      await store.saveRoll(assignmentId: id, weightGrams: 24750);
      await store.auth.signIn(
        'manager@example.invalid',
        'LocalManager!2026',
        role: StaffRole.manager,
      );
      await store.endOperatorAssignment(id);
      await store.endOperatorAssignment(id);
      final data = await store.operatorWorkspace();
      expect(rows(data['submissions']), hasLength(2));
      expect(rows(data['rolls']), hasLength(2));
      expect(rows(data['assignments']).single['active'], isFalse);
      expect(
        rows(data['submissions']).every((s) => s['state'] == 'submitted'),
        isTrue,
      );
      expect(rows((await store.productionReport())['entries']), isEmpty);
      await operator();
      await expectLater(
        store.saveRoll(assignmentId: id, weightGrams: 1000),
        throwsA(isA<MillError>()),
      );
      await expectLater(
        store.saveRoll(assignmentId: id, existing: roll, weightGrams: 2000),
        throwsA(isA<MillError>()),
      );
    },
  );
  testWidgets(
    'End Session removes the active row and retains assignment history',
    (tester) async {
      final now = DateTime.now().toUtc();
      final window = ShiftWindow.at(now);
      await store.assignOperator(
        operatorId: credentials['operator_id'] as String,
        machineId: 1,
        programId: 'local-program-26',
        date: window.date,
        shift: window.shift,
        startsAt: now.subtract(const Duration(minutes: 1)),
        endsAt: now.add(const Duration(hours: 1)),
      );
      final assignment = rows(
        (await store.operatorWorkspace())['assignments'],
      ).single;
      await operator();
      await store.saveRoll(
        assignmentId: assignment['id'] as String,
        weightGrams: 25500,
      );
      await store.auth.signIn(
        'manager@example.invalid',
        'LocalManager!2026',
        role: StaffRole.manager,
      );
      await show(
        tester,
        const OperatorManagementScreen(role: StaffRole.manager),
      );
      final correction = find.byTooltip('Correct Assignment');
      await tester.ensureVisible(correction);
      await tester.tap(correction);
      await tester.pumpAndSettle();
      expect(find.text('Correct Assignment'), findsOneWidget);
      await tap(tester, 'Close');
      await tap(tester, 'End Session');
      expect(find.text('End Session'), findsNothing);
      expect(find.text('No active machine assignments.'), findsOneWidget);
      await tap(tester, 'Assignment History');
      expect(find.text('View Details'), findsOneWidget);
      await tap(tester, 'View Details');
      expect(find.text('25.5'), findsOneWidget);
      expect(find.text('Submitted Production: 25.5 kg'), findsOneWidget);
      expect(find.text('Approved Production Quantity: 0 kg'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
  testWidgets('future machines are absent from the Operator dropdown', (
    tester,
  ) async {
    final now = DateTime.now().toUtc();
    await store.assignOperator(
      operatorId: credentials['operator_id'] as String,
      machineId: 1,
      programId: 'local-program-26',
      date: ShiftWindow.at(now).date,
      shift: ShiftWindow.at(now).shift,
      startsAt: now.add(const Duration(hours: 1)),
      endsAt: now.add(const Duration(hours: 2)),
    );
    await operator();
    await show(tester, const OperatorProductionEntryScreen());
    await tap(tester, 'Assigned Machines');
    expect(find.text('No active machine assignments.'), findsOneWidget);
    expect(find.text('DIA 26'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
