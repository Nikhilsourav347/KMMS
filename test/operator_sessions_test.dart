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
      expect(
        tester
            .widget<DateField>(
              find.byKey(const ValueKey('assignment-start-date')),
            )
            .value,
        indiaToday(),
      );
      tester
          .widget<DateField>(
            find.byKey(const ValueKey('assignment-start-date')),
          )
          .onChanged!(tomorrow);
      await tester.pumpAndSettle();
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
  testWidgets(
    'Day assignment suggests a next-day end and preserves production date and shift',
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
      await tap(tester, 'Day');
      tester
          .widget<DateField>(
            find.byKey(const ValueKey('assignment-start-date')),
          )
          .onChanged!(tomorrow);
      await tester.pumpAndSettle();
      await tap(tester, 'Select Operator');
      await tap(tester, 'Session Operator');
      await tap(tester, 'Select Machine / DIA');
      await tap(tester, 'DIA 26 · Machine 01');
      await tap(tester, 'Select Job Number');
      await tap(
        tester,
        '368 · ARK Garments (sample) · Program 1 · Single Jersey',
      );
      await chooseTime(
        tester,
        'assignment-start-time',
        const TimeOfDay(hour: 21, minute: 0),
      );
      await chooseTime(
        tester,
        'assignment-end-time',
        const TimeOfDay(hour: 9, minute: 30),
      );
      expect(find.text('Overnight Assignment?'), findsOneWidget);
      await tap(tester, 'Use Next Day');
      expect(
        tester
            .widget<DateField>(
              find.byKey(const ValueKey('assignment-end-date')),
            )
            .value,
        tomorrow.add(const Duration(days: 1)),
      );
      await tap(tester, 'Assign Machine & Job');
      final assignment = rows(
        (await store.operatorWorkspace())['assignments'],
      ).single;
      expect(
        DateTime.parse(
          assignment['scheduled_end'] as String,
        ).difference(DateTime.parse(assignment['scheduled_start'] as String)),
        const Duration(hours: 12, minutes: 30),
      );
      expect(assignment['date'], isoDate(tomorrow));
      expect(assignment['shift'], Shift.morning.name);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Manager sees unsent rolls and edits live in a read-only assignment monitor',
    (tester) async {
      final window = ShiftWindow.at(DateTime.now());
      await store.assignOperator(
        operatorId: credentials['operator_id'] as String,
        machineId: 1,
        programId: 'local-program-26',
        date: window.date,
        shift: window.shift,
      );
      final id =
          rows((await store.operatorWorkspace())['assignments']).single['id']
              as String;
      await operator();
      await store.saveRoll(assignmentId: id, weightGrams: 25500);
      final first = rows((await store.operatorWorkspace())['rolls']).single;
      await store.auth.signIn(
        'manager@example.invalid',
        'LocalManager!2026',
        role: StaffRole.manager,
      );
      await show(
        tester,
        const OperatorManagementScreen(role: StaffRole.manager),
      );
      await tap(tester, 'Session Operator');
      expect(find.text('Live Roll Monitoring'), findsOneWidget);
      expect(find.text('Total Rolls: 1'), findsOneWidget);
      expect(find.text('Total Roll Weight: 25.5 kg'), findsOneWidget);
      expect(find.text('Entry Time'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
        findsNothing,
      );
      await operator();
      await store.saveRoll(assignmentId: id, weightGrams: 26000);
      await store.saveRoll(
        assignmentId: id,
        existing: first,
        weightGrams: 24750,
      );
      await store.auth.signIn(
        'manager@example.invalid',
        'LocalManager!2026',
        role: StaffRole.manager,
      );
      await tester.pumpAndSettle();
      expect(find.text('Total Rolls: 2'), findsOneWidget);
      expect(find.text('Total Roll Weight: 50.75 kg'), findsOneWidget);
      expect(
        rows((await store.operatorWorkspace())['rolls']).first['created_at'],
        first['created_at'],
      );
      expect(rows((await store.operatorWorkspace())['submissions']), isEmpty);
      expect(rows((await store.productionReport())['entries']), isEmpty);
      await tap(tester, 'Close');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Pending approvals span all dates and shifts independently of assignment filters',
    (tester) async {
      final dates = [
        indiaToday().subtract(const Duration(days: 2)),
        indiaToday().subtract(const Duration(days: 1)),
      ];
      Object? originalEntry;
      for (var index = 0; index < 2; index++) {
        await store.assignOperator(
          operatorId: credentials['operator_id'] as String,
          machineId: 1,
          programId: 'local-program-26',
          date: dates[index],
          shift: Shift.values[index],
        );
        final assignment = rows(
          (await store.operatorWorkspace())['assignments'],
        ).last;
        await operator();
        await store.saveRoll(
          assignmentId: assignment['id'] as String,
          weightGrams: 25500,
        );
        originalEntry = rows(
          (await store.operatorWorkspace())['rolls'],
        ).last['created_at'];
        await store.submitRolls(assignment['id'] as String);
        await expectLater(
          store.submitRolls(assignment['id'] as String),
          throwsA(isA<MillError>()),
        );
        await store.auth.signIn(
          'manager@example.invalid',
          'LocalManager!2026',
          role: StaffRole.manager,
        );
        await store.endOperatorAssignment(assignment['id'] as String);
      }
      await show(
        tester,
        const OperatorManagementScreen(role: StaffRole.manager),
      );
      expect(find.text('2 pending'), findsOneWidget);
      await tap(tester, 'Night');
      expect(find.text('2 pending'), findsOneWidget);
      await tap(tester, 'Day');
      expect(find.text('2 pending'), findsOneWidget);
      await tap(tester, 'Production Approvals');
      expect(find.text('All Dates'), findsOneWidget);
      expect(find.text('All Shifts'), findsOneWidget);
      expect(find.text('Awaiting Approval: 2'), findsOneWidget);
      expect(
        find.textContaining('${dbDateLabel(isoDate(dates[0]))} · Day Shift'),
        findsOneWidget,
      );
      expect(
        find.textContaining('${dbDateLabel(isoDate(dates[1]))} · Night Shift'),
        findsOneWidget,
      );
      await tap(tester, 'View Roll Details');
      expect(find.text('Entry Date & Time'), findsOneWidget);
      expect(find.text(dbTimeLabel(originalEntry)), findsOneWidget);
      await tap(tester, 'All Shifts');
      await tap(tester, 'Day');
      expect(find.text('Awaiting Approval: 1'), findsOneWidget);
      expect(find.text('2 pending'), findsOneWidget);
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
