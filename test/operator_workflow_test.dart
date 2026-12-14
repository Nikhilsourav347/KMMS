import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ukm/core/auth.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/core/repository.dart';
import 'package:ukm/core/theme.dart';
import 'package:ukm/features/authentication/authentication.dart';
import 'package:ukm/features/operators/operators.dart';
import 'package:ukm/features/production_entry/production.dart';
import 'package:ukm/features/reports/report_model.dart';

import '../tool/operator_preview_backend.dart';

// These exercise the isolated review adapter and shared report calculations.
// Database authorization is separately exercised by the Supabase SQL tests.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LocalOperatorPreview store;
  final date = indiaToday();

  Future<void> manager() async {
    await store.auth.signIn(
      'manager@example.invalid',
      'LocalManager!2026',
      role: StaffRole.manager,
    );
  }

  Future<void> admin() async {
    await store.auth.signIn(
      'admin@example.invalid',
      'LocalAdmin!2026',
      role: StaffRole.admin,
    );
  }

  Future<void> operator(RowData credentials) async {
    await store.auth.signIn(
      credentials['login'] as String,
      credentials['password'] as String,
      role: StaffRole.operator,
    );
    if (store.auth.currentStaff!.passwordChangeRequired) {
      const permanentPassword = 'OperatorSecure!2026';
      await store.auth.changePassword(
        credentials['password'] as String,
        permanentPassword,
      );
      credentials['password'] = permanentPassword;
    }
  }

  Future<RowData> create([
    String name = 'Sample Operator',
    String phone = '9876543210',
  ]) => store.createOperator(
    name: name,
    phone: phone,
    details: 'Isolated review record',
  );
  Future<void> assign(
    RowData credentials, {
    int machine = 1,
    String program = 'local-program-26',
    Shift shift = Shift.morning,
  }) => store.assignOperator(
    operatorId: credentials['operator_id'] as String,
    machineId: machine,
    programId: program,
    date: date,
    shift: shift,
  );
  Future<RowData> workspace() => store.operatorWorkspace(date: date);
  Future<String> assignmentId() async =>
      rows((await workspace())['assignments']).first['id'] as String;
  Future<int> official(String program) async {
    final payload = await store.productionReport();
    return rows(payload['entries'])
        .where((entry) => entry['program_id'] == program)
        .fold<int>(0, (sum, entry) => sum + grams(entry['quantity_kg']));
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = await LocalOperatorPreview.open(watch: false);
    await manager();
  });
  tearDown(() => store.close());

  Future<void> show(WidgetTester tester, Widget screen) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [millDataProvider.overrideWithValue(store)],
        child: MaterialApp(theme: millTheme(Brightness.light), home: screen),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    final target = find.text(text).last;
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label,
  );

  test(
    'initial password allows production and voluntary changes omit plaintext',
    () async {
      final credentials = await create('Kumar');
      expect(credentials['password'], 'Kumar98765');
      await assign(credentials);
      await store.auth.signIn(
        credentials['login'] as String,
        credentials['password'] as String,
        role: StaffRole.operator,
      );
      expect(store.auth.currentStaff!.passwordChangeRequired, isFalse);
      expect(
        rows((await store.operatorWorkspace())['assignments']),
        hasLength(1),
      );
      await expectLater(
        store.auth.changePassword('wrong', 'OperatorSecure!2026'),
        throwsA(isA<MillError>()),
      );
      await store.auth.changePassword('Kumar98765', 'OperatorSecure!2026');
      expect(store.auth.currentStaff!.passwordChangeRequired, isFalse);
      await store.saveOwnOperator(
        name: 'Kumar K',
        details: 'Updated personal details',
      );
      final profile = await store.auth.profile();
      expect(profile['full_name'], 'Kumar K');
      expect(profile['phone'], '9876543210');
      final preferences = await SharedPreferences.getInstance();
      for (final key in preferences.getKeys().where(
        (key) => key.startsWith('kmms_operator_local_review'),
      )) {
        final stored = preferences.getString(key)!;
        expect(stored, isNot(contains('Kumar98765')));
        expect(stored, isNot(contains('OperatorSecure!2026')));
        expect(stored, contains('password_hash'));
      }
      final restored = await LocalOperatorPreview.open(watch: false);
      addTearDown(restored.close);
      await restored.auth.signIn(
        '9876543210',
        'OperatorSecure!2026',
        role: StaffRole.operator,
      );
      expect(restored.auth.currentStaff!.passwordChangeRequired, isFalse);
      expect(
        rows((await restored.operatorWorkspace())['assignments']),
        hasLength(1),
      );
    },
  );

  test(
    'approval corrections apply only their difference and cancellation reverses once',
    () async {
      final credentials = await create();
      await assign(credentials);
      final assignment = await assignmentId();
      await store.saveProduction('local-job-368', date, Shift.morning, [
        {
          'program_id': 'local-program-26',
          'quantity_kg': '100',
          'version': null,
        },
      ]);
      await operator(credentials);
      await store.saveRoll(assignmentId: assignment, weightGrams: 25500);
      await store.saveRoll(assignmentId: assignment, weightGrams: 26000);
      await store.submitRolls(assignment);
      await manager();
      var submission = rows((await workspace())['submissions']).single;
      await store.reviewRolls(
        submissionId: submission['id'] as String,
        approve: true,
      );
      submission = Map<String, dynamic>.from(
        rows((await workspace())['submissions']).single,
      );
      expect(await official('local-program-26'), 151500);
      final corrected = [
        for (final (index, roll) in rows(submission['rolls']).indexed)
          {'id': roll['id'], 'weight_kg': index == 0 ? '23.5' : '26'},
      ];
      await store.editApproval(
        submission: submission,
        rolls: corrected,
        reason: 'Corrected roll scale reading',
      );
      await store.editApproval(
        submission: submission,
        rolls: corrected,
        reason: 'Corrected roll scale reading',
      );
      expect(await official('local-program-26'), 149500);
      final current = Map<String, dynamic>.from(
        rows((await workspace())['submissions']).single,
      );
      expect(rows(current['reviews']).single['old_quantity_kg'], '51.5');
      expect(rows(current['reviews']).single['new_quantity_kg'], '49.5');
      await store.cancelApproval(
        submission: current,
        reason: 'Return both rolls for checking',
      );
      await store.cancelApproval(
        submission: current,
        reason: 'Return both rolls for checking',
      );
      expect(await official('local-program-26'), 100000);
      var data = await workspace();
      expect(rows(data['submissions']).single['state'], 'cancelled');
      expect(rows(data['submissions']).single['effective_approved_kg'], '0');
      expect(rows(data['submissions']).single['original_approved_kg'], '51.5');
      expect(rows(data['submissions']).single['rolls'], hasLength(2));
      expect(rows(data['submissions']).single['reviews'], hasLength(2));
      await operator(credentials);
      expect(
        rows(
          (await workspace())['rolls'],
        ).every((roll) => roll['editable'] == true),
        isTrue,
      );
      await store.submitRolls(assignment);
      await manager();
      data = await workspace();
      final resubmitted = rows(data['submissions']).last;
      await store.reviewRolls(
        submissionId: resubmitted['id'] as String,
        approve: true,
      );
      expect(await official('local-program-26'), 149500);
      final report = ReportData(
        ReportRequest(kind: ReportKind.shift, start: date, end: date),
        await store.productionReport(start: date, end: date),
      );
      expect(report.period, 149500);
    },
  );

  testWidgets(
    'approval history edits weights, cancels once, and keeps work history',
    (tester) async {
      final credentials = await create();
      final shift = ShiftWindow.at(DateTime.now()).shift;
      await assign(credentials, shift: shift);
      final assignment = await assignmentId();
      await operator(credentials);
      await store.saveRoll(assignmentId: assignment, weightGrams: 25500);
      await store.submitRolls(assignment);
      await manager();
      final submission = rows((await workspace())['submissions']).single;
      await store.reviewRolls(
        submissionId: submission['id'] as String,
        approve: true,
      );
      await show(
        tester,
        const Scaffold(body: OperatorManagementScreen(role: StaffRole.manager)),
      );
      await tap(tester, 'Approval History');
      expect(find.text('Overall Approved Production: 25.5 kg'), findsOneWidget);
      final menu = find.byType(PopupMenuButton<String>).last;
      await tester.ensureVisible(menu);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tap(tester, 'Edit Approval');
      await tester.enterText(field('Roll 1 Weight (kg)'), '24.5');
      await tester.enterText(
        field('Correction reason'),
        'Corrected scale reading',
      );
      await tester.pump();
      expect(find.text('Production Adjustment: -1 kg'), findsOneWidget);
      await tap(tester, 'Save Correction');
      expect(await official('local-program-26'), 24500);
      await tester.tap(find.byType(PopupMenuButton<String>).last);
      await tester.pumpAndSettle();
      await tap(tester, 'Cancel Approval');
      await tester.enterText(
        field('Cancellation reason'),
        'Recheck the entire roll',
      );
      await tap(tester, 'Confirm Cancellation');
      expect(await official('local-program-26'), 0);
      expect(find.text('Overall Approved Production: 0 kg'), findsOneWidget);
      await tap(tester, 'Operators');
      await tester.tap(find.byType(PopupMenuButton<String>).last);
      await tester.pumpAndSettle();
      await tap(tester, 'View Work History');
      expect(find.text('Date Total: 0 kg'), findsOneWidget);
      expect(find.text('${shift.label} Shift Total: 0 kg'), findsOneWidget);
      expect(find.text('ARK Garments (sample)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Operator login accepts copied credentials with surrounding spaces',
    (tester) async {
      final credentials = await create();
      await store.auth.signOut();
      Staff? signedIn;
      await show(
        tester,
        LoginScreen(auth: store.auth, onSignIn: (staff) => signedIn = staff),
      );
      await tap(tester, 'Operator Login');
      await tester.enterText(
        field('Mobile Number'),
        ' ${credentials['login']} ',
      );
      await tester.enterText(field('Password'), ' ${credentials['password']} ');
      await tap(tester, 'Login');
      expect(signedIn?.name, 'Sample Operator');
      expect(signedIn?.role, StaffRole.operator);
      expect(find.text('The login or password is incorrect.'), findsNothing);
    },
  );

  testWidgets('permanent Operator passwords preserve surrounding spaces', (
    tester,
  ) async {
    final credentials = await create();
    await operator(credentials);
    const spacedPassword = '  OperatorPassword!2026  ';
    await store.auth.changePassword(
      credentials['password'] as String,
      spacedPassword,
    );
    await store.auth.signOut();
    Staff? signedIn;
    await show(
      tester,
      LoginScreen(auth: store.auth, onSignIn: (staff) => signedIn = staff),
    );
    await tap(tester, 'Operator Login');
    await tester.enterText(
      field('Mobile Number'),
      credentials['login'] as String,
    );
    await tester.enterText(field('Password'), spacedPassword);
    await tap(tester, 'Login');
    expect(signedIn?.role, StaffRole.operator);
    expect(signedIn?.passwordChangeRequired, isFalse);
    expect(find.text('The login or password is incorrect.'), findsNothing);
  });

  testWidgets(
    'mobile Manager creates an operator and assigns an individual program',
    (tester) async {
      await show(
        tester,
        const Scaffold(body: OperatorManagementScreen(role: StaffRole.manager)),
      );
      expect(find.text('Production Approvals'), findsOneWidget);
      await tap(tester, 'Add Operator');
      await tester.enterText(field('Operator Name'), 'UI Operator');
      await tester.enterText(field('Mobile Number'), '9876543215');
      await tap(tester, 'Create Operator');
      expect(find.text('Operator Account Created'), findsOneWidget);
      expect(find.text('Mobile Login: 9876543215'), findsOneWidget);
      expect(find.text('Password: UIOperator98765'), findsOneWidget);
      expect(find.byTooltip('Copy mobile login'), findsOneWidget);
      expect(find.byTooltip('Copy operator password'), findsOneWidget);
      expect(find.textContaining('Employee ID'), findsNothing);
      await tap(tester, 'Close');
      await tap(tester, 'Select Operator');
      await tap(tester, 'UI Operator');
      await tap(tester, 'Select Machine / DIA');
      await tap(tester, 'DIA 26 · Machine 01');
      await tap(tester, 'Select Job Number');
      await tap(
        tester,
        '368 · ARK Garments (sample) · Program 1 · Single Jersey',
      );
      expect(find.text('Ordered Quantity: 1600 kg'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Assign Machine & Job'),
            )
            .onPressed,
        isNull,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('assignment-end-time')),
      );
      await tester.tap(find.byKey(const ValueKey('assignment-end-time')));
      await tester.pumpAndSettle();
      await tap(tester, 'Set Time');
      await tap(tester, 'Assign Machine & Job');
      final data = await store.operatorWorkspace(date: date);
      expect(
        rows(data['assignments']).single['program_id'],
        'local-program-26',
      );
      expect(rows(data['operators']).single['name'], 'UI Operator');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mobile Operator uses DIA cards and simple roll entry without approval status clutter',
    (tester) async {
      final credentials = await create();
      final window = ShiftWindow.at(DateTime.now());
      await store.assignOperator(
        operatorId: credentials['operator_id'] as String,
        machineId: 1,
        programId: 'local-program-26',
        date: window.date,
        shift: window.shift,
      );
      await operator(credentials);
      final assignment = rows(
        (await store.operatorWorkspace())['assignments'],
      ).single;
      await show(
        tester,
        OperatorDashboard(
          staff: store.auth.currentStaff!,
          logout: () async {},
          theme: ThemeMode.light,
          onTheme: (_) {},
        ),
      );
      await tap(tester, 'Production Entry');
      await tap(tester, 'Assigned Machines');
      final card = find.byKey(ValueKey('operator-machine-${assignment['id']}'));
      expect(
        find
            .descendant(of: card, matching: find.byType(Text))
            .evaluate()
            .map((element) => (element.widget as Text).data),
        ['DIA 26'],
      );
      expect(find.textContaining('ARK Garments'), findsNothing);
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(find.text('Job Number: 368'), findsOneWidget);
      expect(find.text('Ordered Quantity: 1600 kg'), findsOneWidget);
      await tap(tester, 'Add Roll');
      expect(find.text('Roll Number: 1'), findsOneWidget);
      await tester.enterText(field('Roll Weight (kg)'), '25.50');
      await tap(tester, 'Save Roll');
      await tap(tester, 'Add Roll');
      expect(find.text('Roll Number: 2'), findsOneWidget);
      await tester.enterText(field('Roll Weight (kg)'), '26');
      await tap(tester, 'Save Roll');
      expect(find.text('Total Roll Weight: 51.5 kg'), findsNWidgets(2));
      expect(find.text('Total Rolls: 2'), findsOneWidget);
      expect(find.text('Approved'), findsNothing);
      expect(find.text('Pending Approval'), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tap(tester, 'Submit for Manager Approval');
      expect(find.text('Rolls submitted to your manager.'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Edit'), findsNothing);
      expect(find.text('25.5'), findsOneWidget);
      expect(find.text('26'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Manager returns rolls with a correction message, approves resubmission, and Admin inspects read only',
    (tester) async {
      final credentials = await create();
      final shift = ShiftWindow.at(DateTime.now()).shift;
      await assign(credentials, shift: shift);
      final assignment = await assignmentId();
      await operator(credentials);
      await store.saveRoll(assignmentId: assignment, weightGrams: 25500);
      await store.submitRolls(assignment);
      await manager();
      await show(
        tester,
        const Scaffold(body: OperatorManagementScreen(role: StaffRole.manager)),
      );
      await tap(tester, 'Production Approvals');
      expect(find.text('Awaiting Approval: 1'), findsOneWidget);
      expect(
        find.text('Cumulative Production Before Approval'),
        findsOneWidget,
      );
      expect(find.text('Cumulative Production After Approval'), findsOneWidget);
      expect(find.text('View Roll Details'), findsOneWidget);
      await tap(tester, 'Request Correction');
      await tester.enterText(
        field('Correction message'),
        'Please recheck this roll weight.',
      );
      await tap(tester, 'Return Rolls');
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Awaiting Approval: 0'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(await official('local-program-26'), 0);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await operator(credentials);
      final returned = rows((await workspace())['rolls']).single;
      expect(
        rows((await workspace())['submissions']).single['message'],
        'Please recheck this roll weight.',
      );
      await store.saveRoll(
        assignmentId: assignment,
        existing: returned,
        weightGrams: 25750,
      );
      await store.submitRolls(assignment);
      await manager();
      await show(
        tester,
        const Scaffold(body: OperatorManagementScreen(role: StaffRole.manager)),
      );
      await tap(tester, 'Production Approvals');
      expect(
        find.text('Total Submitted Roll Weight: 25.75 kg'),
        findsOneWidget,
      );
      await tap(tester, 'Approve Production');
      await tap(tester, 'Confirm Approval');
      expect(find.text('Awaiting Approval: 0'), findsOneWidget);
      expect(find.text('Production Approved Successfully'), findsOneWidget);
      expect(find.text('Approved Production: 25.75 kg'), findsOneWidget);
      await tap(tester, 'Close');
      expect(await official('local-program-26'), 25750);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await admin();
      await show(
        tester,
        const Scaffold(body: OperatorManagementScreen(role: StaffRole.admin)),
      );
      expect(find.text('Live Operator Assignments'), findsOneWidget);
      expect(find.text('Stopped'), findsOneWidget);
      expect(find.text('Add Operator'), findsNothing);
      expect(find.text('Assign Machine & Job'), findsNothing);
      expect(find.text('Approve Production'), findsNothing);
      expect(find.text('Request Correction'), findsNothing);
      expect(find.byType(PopupMenuButton<String>), findsNothing);
      await tap(tester, 'Sample Operator');
      expect(find.text('Mobile Number: 9876543210'), findsOneWidget);
      expect(
        find.text('Additional Details: Isolated review record'),
        findsOneWidget,
      );
      expect(find.text('Job Number: 368'), findsOneWidget);
      await tap(tester, 'View Work History');
      await tap(tester, 'View Details');
      expect(
        find.text('Approved Production Quantity: 25.75 kg'),
        findsOneWidget,
      );
      expect(find.text('25.75'), findsOneWidget);
      expect(find.text('Edit'), findsNothing);
      await tap(tester, 'Close');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'existing Production Entry edits only the manual portion of mixed production',
    (tester) async {
      final credentials = await create();
      await assign(credentials);
      final assignment = await assignmentId();
      await store.saveProduction('local-job-368', date, Shift.morning, [
        {
          'program_id': 'local-program-26',
          'quantity_kg': '100',
          'version': null,
        },
      ]);
      await operator(credentials);
      await store.saveRoll(assignmentId: assignment, weightGrams: 25500);
      await store.submitRolls(assignment);
      await manager();
      await store.reviewRolls(
        submissionId:
            rows((await workspace())['submissions']).single['id'] as String,
        approve: true,
      );
      await show(tester, const Scaffold(body: ProductionScreen()));
      await tap(tester, 'Production date');
      await tap(tester, 'OK');
      await tap(tester, 'Day');
      await tester.tap(find.byType(DropdownButton<String>));
      await tester.pumpAndSettle();
      await tap(tester, '26');
      await tap(tester, 'Select job number');
      await tap(tester, '368 · ARK Garments (sample)');
      final manual = field('Day Shift Manual Production (kg)');
      expect(manual, findsOneWidget);
      expect(tester.widget<TextField>(manual).controller!.text, '100');
      expect(
        find.text(
          '25.5 kg from approved operator rolls is included separately.',
        ),
        findsOneWidget,
      );
      await tester.ensureVisible(manual);
      await tester.enterText(manual, '120');
      final save = find.byKey(
        const ValueKey('save-production-local-program-26'),
      );
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(await official('local-program-26'), 145500);
      final sheet = await store.productionSheet(
        'local-job-368',
        date,
        Shift.morning,
      );
      final saved = rows(sheet['programs']).first;
      expect(grams(saved['manual_kg']), 120000);
      expect(grams(saved['approved_operator_kg']), 25500);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'operator profiles persist and duplicate accounts are prevented',
    () async {
      final credentials = await create();
      expect(credentials['password'], 'SampleOperator98765');
      await expectLater(
        create('Duplicate', '9876543210'),
        throwsA(isA<MillError>()),
      );
      final restored = await LocalOperatorPreview.open(watch: false);
      addTearDown(restored.close);
      expect((await restored.auth.restore())!.role, StaffRole.manager);
      final profiles = rows((await restored.operatorWorkspace())['operators']);
      expect(profiles.single['name'], 'Sample Operator');
      expect(profiles.single['phone'], '9876543210');
      expect(profiles.single.containsKey('password'), isFalse);
    },
  );

  test(
    'physical machine intervals cannot overlap even across shifts',
    () async {
      final one = await create();
      final two = await create('Second Operator', '9876543211');
      await assign(one);
      await expectLater(assign(two), throwsA(isA<MillError>()));
      await assign(one, machine: 2, program: 'local-program-30');
      await expectLater(
        assign(two, shift: Shift.night),
        throwsA(isA<MillError>()),
      );
      await store.assignOperator(
        operatorId: two['operator_id'] as String,
        machineId: 1,
        programId: 'local-program-26',
        date: date,
        shift: Shift.night,
        startsAt: DateTime.now().toUtc().add(const Duration(hours: 5)),
        endsAt: DateTime.now().toUtc().add(const Duration(hours: 6)),
      );
      final assignments = rows((await workspace())['assignments']);
      expect(assignments, hasLength(3));
      expect(
        assignments.where((row) => row['operator_id'] == one['operator_id']),
        hasLength(2),
      );
      await expectLater(
        assign(two, machine: 3, program: 'local-program-26'),
        throwsA(isA<MillError>()),
      );
    },
  );

  test(
    'operator access is scoped to their assignments and roll identities',
    () async {
      final one = await create();
      final two = await create('Other Operator', '9876543211');
      await assign(one);
      await assign(two, machine: 2, program: 'local-program-30');
      final all = rows((await workspace())['assignments']);
      final own = all.firstWhere(
        (row) => row['operator_id'] == one['operator_id'],
      );
      final other = all.firstWhere(
        (row) => row['operator_id'] == two['operator_id'],
      );
      await operator(one);
      final data = await workspace();
      expect(rows(data['assignments']).single['id'], own['id']);
      expect(rows(data['operators']).single['id'], one['operator_id']);
      expect(rows(data['machines']), isEmpty);
      expect(rows(data['programs']), isEmpty);
      await expectLater(
        store.saveRoll(assignmentId: other['id'] as String, weightGrams: 1000),
        throwsA(isA<MillError>()),
      );
      await expectLater(store.jobs(), throwsA(isA<MillError>()));
      await expectLater(store.productionReport(), throwsA(isA<MillError>()));
      await expectLater(
        create('Escalation', '9876543212'),
        throwsA(isA<MillError>()),
      );
    },
  );

  test(
    'rolls number sequentially and retain exact decimal totals after edits',
    () async {
      final credentials = await create();
      await assign(credentials);
      final assignment = await assignmentId();
      await operator(credentials);
      for (final weight in [25500, 26000, 24750, 25250]) {
        await store.saveRoll(assignmentId: assignment, weightGrams: weight);
      }
      var rolls = rows((await workspace())['rolls']);
      expect(rolls.map((row) => row['roll_number']), [1, 2, 3, 4]);
      expect(
        rolls.fold<int>(0, (sum, row) => sum + grams(row['weight_kg'])),
        101500,
      );
      final old = {...rolls.first};
      await store.saveRoll(
        assignmentId: assignment,
        existing: old,
        weightGrams: 25501,
      );
      rolls = rows((await workspace())['rolls']);
      expect(
        rolls.fold<int>(0, (sum, row) => sum + grams(row['weight_kg'])),
        101501,
      );
      await expectLater(
        store.saveRoll(assignmentId: assignment, weightGrams: 0),
        throwsA(isA<MillError>()),
      );
      await expectLater(
        store.saveRoll(assignmentId: assignment, weightGrams: -1),
        throwsA(isA<MillError>()),
      );
    },
  );

  test(
    'submitted rolls lock and only Manager approval updates official production once',
    () async {
      final credentials = await create();
      await assign(credentials);
      final assignment = await assignmentId();
      await store.saveProduction('local-job-368', date, Shift.morning, [
        {
          'program_id': 'local-program-26',
          'quantity_kg': '100',
          'version': null,
        },
      ]);
      await operator(credentials);
      await store.saveRoll(assignmentId: assignment, weightGrams: 25500);
      await store.saveRoll(assignmentId: assignment, weightGrams: 26000);
      await store.submitRolls(assignment);
      final submitted = rows((await workspace())['rolls']);
      expect(submitted.every((row) => row['editable'] == false), isTrue);
      await expectLater(
        store.saveRoll(
          assignmentId: assignment,
          existing: submitted.first,
          weightGrams: 1000,
        ),
        throwsA(isA<MillError>()),
      );
      await expectLater(
        store.submitRolls(assignment),
        throwsA(isA<MillError>()),
      );
      await manager();
      expect(await official('local-program-26'), 100000);
      final submission = rows((await workspace())['submissions']).single;
      expect(grams(submission['weight_kg']), 51500);
      await store.reviewRolls(
        submissionId: submission['id'] as String,
        approve: true,
      );
      await store.reviewRolls(
        submissionId: submission['id'] as String,
        approve: true,
      );
      expect(await official('local-program-26'), 151500);
      final program = (await store.programs('local-job-368')).first;
      expect(grams(program['balance_kg']), 1448500);
      expect(program['completed'], false);
      final sheet = await store.productionSheet(
        'local-job-368',
        date,
        Shift.morning,
      );
      final row = rows(sheet['programs']).first;
      expect(grams(row['shift_kg']), 151500);
      expect(grams(row['manual_kg']), 100000);
      expect(grams(row['approved_operator_kg']), 51500);
      await store.saveProduction('local-job-368', date, Shift.morning, [
        {
          'program_id': 'local-program-26',
          'quantity_kg': '120',
          'version': row['shift_version'],
        },
      ]);
      expect(await official('local-program-26'), 171500);
      final report = ReportData(
        ReportRequest(kind: ReportKind.shift, start: date, end: date),
        await store.productionReport(start: date, end: date),
      );
      expect(report.period, 171500);
      final entry = rows((await store.productionReport())['entries']).single;
      await expectLater(
        store.deleteProduction(entry),
        throwsA(isA<MillError>()),
      );
      await operator(credentials);
      await store.saveRoll(assignmentId: assignment, weightGrams: 10000);
      await store.submitRolls(assignment);
      await manager();
      final next = rows((await workspace())['submissions']).last;
      expect(grams(next['weight_kg']), 10000);
      expect(rows(next['rolls']).single['roll_number'], 3);
      await store.reviewRolls(
        submissionId: next['id'] as String,
        approve: true,
      );
      expect(await official('local-program-26'), 181500);
    },
  );

  test(
    'Manager correction returns eligible rolls without recording production',
    () async {
      final credentials = await create();
      await assign(credentials);
      final assignment = await assignmentId();
      await operator(credentials);
      await store.saveRoll(assignmentId: assignment, weightGrams: 25500);
      await store.submitRolls(assignment);
      await manager();
      final submission = rows((await workspace())['submissions']).single;
      await store.reviewRolls(
        submissionId: submission['id'] as String,
        approve: false,
        message: 'Please check the roll weight.',
      );
      expect(await official('local-program-26'), 0);
      await operator(credentials);
      var data = await workspace();
      expect(
        rows(data['submissions']).single['message'],
        'Please check the roll weight.',
      );
      final roll = rows(data['rolls']).single;
      expect(roll['editable'], true);
      await store.saveRoll(
        assignmentId: assignment,
        existing: roll,
        weightGrams: 25750,
      );
      await store.submitRolls(assignment);
      await manager();
      data = await workspace();
      final next = rows(data['submissions']).last;
      expect(grams(next['weight_kg']), 25750);
      await store.reviewRolls(
        submissionId: next['id'] as String,
        approve: true,
      );
      expect(await official('local-program-26'), 25750);
    },
  );

  test(
    'Admin monitors profiles and production but cannot assign or approve',
    () async {
      final credentials = await create();
      await assign(credentials);
      final assignment = await assignmentId();
      await operator(credentials);
      await store.saveRoll(assignmentId: assignment, weightGrams: 5000);
      await store.submitRolls(assignment);
      await admin();
      final data = await workspace();
      expect(rows(data['operators']).single['name'], 'Sample Operator');
      expect(rows(data['assignments']).single['machine_id'], 1);
      expect(rows(data['rolls']).single['roll_number'], 1);
      await expectLater(
        create('Blocked', '9876543211'),
        throwsA(isA<MillError>()),
      );
      await expectLater(
        assign(credentials, shift: Shift.night),
        throwsA(isA<MillError>()),
      );
      await expectLater(
        store.reviewRolls(
          submissionId: rows(data['submissions']).single['id'] as String,
          approve: true,
        ),
        throwsA(isA<MillError>()),
      );
      await expectLater(
        store.saveRoll(assignmentId: assignment, weightGrams: 1000),
        throwsA(isA<MillError>()),
      );
    },
  );

  test(
    'ending and reassigning keeps earlier pending production tied to its original program',
    () async {
      final one = await create();
      final two = await create('Second Operator', '9876543211');
      await assign(one);
      final assignment = await assignmentId();
      await operator(one);
      await store.saveRoll(assignmentId: assignment, weightGrams: 25000);
      await store.submitRolls(assignment);
      await manager();
      await store.endOperatorAssignment(assignment);
      await assign(two, program: 'local-program-26-extra');
      final data = await workspace();
      expect(rows(data['assignments']), hasLength(2));
      expect(rows(data['rolls']).single['assignment_id'], assignment);
      await store.reviewRolls(
        submissionId: rows(data['submissions']).single['id'] as String,
        approve: true,
      );
      expect(await official('local-program-26'), 25000);
      expect(await official('local-program-26-extra'), 0);
    },
  );

  test(
    'contact updates keep login stable and deactivation preserves historical records',
    () async {
      final credentials = await create();
      await assign(credentials);
      final profile = rows((await workspace())['operators']).single;
      await store.saveOperator(
        operator: profile,
        name: 'Renamed Operator',
        phone: '9876543222',
        enabled: true,
      );
      await operator(credentials);
      expect(store.auth.currentStaff!.name, 'Renamed Operator');
      await manager();
      final reset = await store.resetOperatorPassword(
        credentials['operator_id'] as String,
      );
      expect(reset['login'], '9876543210');
      await operator(reset);
      await manager();
      await store.saveOperator(
        operator: profile,
        name: 'Renamed Operator',
        phone: '9876543222',
        enabled: false,
      );
      await expectLater(operator(reset), throwsA(isA<MillError>()));
      expect(rows((await workspace())['assignments']), hasLength(1));
      expect(rows((await workspace())['operators']).single['enabled'], false);
    },
  );

  test(
    'only approved production unlocks manual completion at 90 percent',
    () async {
      final credentials = await create();
      await assign(credentials);
      final assignment = await assignmentId();
      await store.saveProduction('local-job-368', date, Shift.morning, [
        {
          'program_id': 'local-program-26',
          'quantity_kg': '1400',
          'version': null,
        },
      ]);
      expect((await store.programs('local-job-368')).first['ready'], false);
      await operator(credentials);
      await store.saveRoll(assignmentId: assignment, weightGrams: 50000);
      await store.submitRolls(assignment);
      await manager();
      var program = (await store.programs('local-job-368')).first;
      expect(program['ready'], false);
      await store.reviewRolls(
        submissionId:
            rows((await workspace())['submissions']).single['id'] as String,
        approve: true,
      );
      program = (await store.programs('local-job-368')).first;
      expect(program['ready'], true);
      expect(program['completed'], false);
      await store.completeProgram(program, 'Sample yarn shortage');
      program = (await store.programs('local-job-368')).first;
      expect(program['completed'], true);
      expect(grams(program['loss_kg']), 150000);
      await expectLater(
        assign(credentials, shift: Shift.night),
        throwsA(isA<MillError>()),
      );
      await operator(credentials);
      await expectLater(
        store.saveRoll(assignmentId: assignment, weightGrams: 1000),
        throwsA(isA<MillError>()),
      );
    },
  );
}
