import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ukm/app/startup.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/core/repository.dart';
import 'package:ukm/core/theme.dart';
import 'package:ukm/core/widgets.dart';
import 'package:ukm/features/operators/operators.dart';

import '../tool/operator_preview_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LocalOperatorPreview store;
  late RowData credentials;
  bool appOwnsBackend = false;

  setUp(() async {
    appOwnsBackend = false;
    SharedPreferences.setMockInitialValues({});
    store = await LocalOperatorPreview.open(watch: false);
    await store.auth.signIn(
      'manager@example.invalid',
      'LocalManager!2026',
      role: StaffRole.manager,
    );
    credentials = await store.createOperator(
      name: 'Kumar',
      phone: '9876543210',
      details: 'Sample personal details',
    );
  });
  tearDown(() async {
    if (!appOwnsBackend) await store.close();
  });

  Future<void> signIn({bool changePassword = true}) async {
    await store.auth.signIn(
      credentials['login'] as String,
      credentials['password'] as String,
      role: StaffRole.operator,
    );
    if (changePassword) {
      await store.auth.changePassword(
        credentials['password'] as String,
        'OperatorSecure!2026',
      );
      credentials['password'] = 'OperatorSecure!2026';
    }
  }

  Future<void> show(
    WidgetTester tester,
    Widget screen, {
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [millDataProvider.overrideWithValue(store)],
        child: MaterialApp(theme: millTheme(brightness), home: screen),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    final action = find.widgetWithText(FilledButton, text);
    final target = action.evaluate().isEmpty
        ? find.text(text).last
        : action.last;
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.byWidgetPredicate(
    (widget) => widget is TextField && widget.decoration?.labelText == label,
  );

  OperatorDashboard dashboard({Future<void> Function()? logout}) =>
      OperatorDashboard(
        staff: store.auth.currentStaff!,
        logout: logout ?? store.auth.signOut,
        theme: ThemeMode.light,
        onTheme: (_) {},
      );

  testWidgets(
    'Operator dashboard has one operation and exactly three profile actions',
    (tester) async {
      await signIn();
      await show(tester, dashboard());
      expect(find.byType(Logo), findsOneWidget);
      expect(find.text(companyName), findsOneWidget);
      expect(find.text('Machine Operations'), findsOneWidget);
      expect(find.text('Kumar'), findsOneWidget);
      expect(find.text('9876543210'), findsOneWidget);
      expect(find.text('Production Entry'), findsOneWidget);
      expect(find.byIcon(Icons.logout), findsNothing);
      expect(find.text('Logout'), findsNothing);
      await tester.tap(find.byTooltip('Profile'));
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenuItem<String>), findsNWidgets(3));
      expect(find.text('Edit Details'), findsOneWidget);
      expect(find.text('Change Password'), findsOneWidget);
      expect(find.text('Logout'), findsOneWidget);
      await tap(tester, 'Edit Details');
      expect(field('Mobile Number'), findsNothing);
      expect(field('Login mobile'), findsNothing);
      expect(find.byTooltip('Choose profile photo'), findsOneWidget);
      await tester.enterText(field('Display name'), 'Kumar K');
      await tester.enterText(
        field('Additional details'),
        'Personal detail correction',
      );
      await tap(tester, 'Save Details');
      final profile = await store.auth.profile();
      expect(profile['full_name'], 'Kumar K');
      expect(profile['details'], 'Personal detail correction');
      expect(profile['phone'], '9876543210');
      expect(tester.takeException(), isNull);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'Assigned Machines sorts DIA options and highlights selection in ${brightness.name}',
      (tester) async {
        final window = ShiftWindow.at(DateTime.now());
        for (final (machine, program) in [
          (3, 'local-program-rib'),
          (2, 'local-program-30'),
          (1, 'local-program-26'),
        ]) {
          await store.assignOperator(
            operatorId: credentials['operator_id'] as String,
            machineId: machine,
            programId: program,
            date: window.date,
            shift: window.shift,
          );
        }
        await signIn();
        await show(
          tester,
          const OperatorProductionEntryScreen(),
          brightness: brightness,
        );
        expect(find.text('Job Number: 368'), findsNothing);
        await tap(tester, 'Assigned Machines');
        final data = await store.operatorWorkspace(
          date: window.date,
          shift: window.shift,
        );
        final assignments = rows(data['assignments']);
        final options = find.byWidgetPredicate(
          (widget) =>
              widget is TextButton &&
              widget.key is ValueKey<String> &&
              (widget.key as ValueKey<String>).value.startsWith(
                'operator-machine-',
              ),
        );
        expect(
          tester
              .widgetList<TextButton>(options)
              .map((button) => (button.child as Text).data),
          ['DIA 26', 'DIA 30', 'DIA 32 RIB'],
        );
        final selected = assignments.firstWhere(
          (row) => row['machine_id'] == 2,
        );
        final option = find.byKey(
          ValueKey('operator-machine-${selected['id']}'),
        );
        await tester.tap(option);
        await tester.pumpAndSettle();
        final style = tester.widget<TextButton>(option).style!;
        expect(style.backgroundColor!.resolve({}), const Color(0xFF264F85));
        expect(style.foregroundColor!.resolve({}), Colors.white);
        expect(find.byType(OperatorAssignmentScreen), findsNothing);
        expect(find.text('Job Number: 368'), findsOneWidget);
        expect(find.text('Ordered Quantity: 1200 kg'), findsOneWidget);
        expect(find.textContaining('Remaining Balance'), findsNothing);
        await tap(tester, 'Add Roll');
        expect(find.text('Roll Number: 1'), findsOneWidget);
        await tester.enterText(field('Roll Weight (kg)'), '25.125');
        await tap(tester, 'Save Roll');
        expect(find.text('Total Roll Weight: 25.125 kg'), findsNWidgets(2));
        await tap(tester, 'Add Roll');
        expect(find.text('Roll Number: 2'), findsOneWidget);
        await tester.enterText(field('Roll Weight (kg)'), '26');
        await tap(tester, 'Save Roll');
        expect(find.text('Total Rolls: 2'), findsOneWidget);
        expect(find.text('Total Roll Weight: 51.125 kg'), findsNWidgets(2));
        await tap(tester, 'Submit for Manager Approval');
        expect(find.text('Rolls submitted to your manager.'), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is TextButton &&
                widget.child is Text &&
                (widget.child as Text).data == 'Edit',
          ),
          findsNothing,
        );
        expect(find.text('25.125'), findsOneWidget);
        expect(find.text('Approved'), findsNothing);
        expect(find.text('Pending Approval'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Operator password form validates current password and confirmation, then changes securely',
    (tester) async {
      await signIn();
      bool changed = false;
      await show(
        tester,
        OperatorPasswordChangeScreen(
          auth: store.auth,
          onChanged: () => changed = true,
        ),
      );
      await tester.enterText(field('Current password'), 'wrong');
      await tester.enterText(field('New password'), 'NextOperator!2026');
      await tester.enterText(field('Confirm password'), 'different');
      await tap(tester, 'Change Password');
      expect(find.text('Passwords do not match.'), findsOneWidget);
      expect(changed, isFalse);
      await tester.enterText(field('Confirm password'), 'NextOperator!2026');
      await tap(tester, 'Change Password');
      expect(changed, isFalse);
      expect(
        find.text(
          'Enter the current password and a new password of at least 12 characters.',
        ),
        findsOneWidget,
      );
      await tester.enterText(field('Current password'), 'OperatorSecure!2026');
      await tap(tester, 'Change Password');
      expect(changed, isTrue);
      await store.auth.signOut();
      await store.auth.signIn(
        credentials['login'] as String,
        'NextOperator!2026',
        role: StaffRole.operator,
      );
      expect(store.auth.currentStaff!.passwordChangeRequired, isFalse);
    },
  );

  testWidgets('Operator logout is accessible only inside profile menu', (
    tester,
  ) async {
    await signIn();
    bool loggedOut = false;
    await show(
      tester,
      dashboard(
        logout: () async {
          await store.auth.signOut();
          loggedOut = true;
        },
      ),
    );
    expect(find.text('Logout'), findsNothing);
    expect(find.byIcon(Icons.logout), findsNothing);
    await tester.tap(find.byTooltip('Profile'));
    await tester.pumpAndSettle();
    await tap(tester, 'Logout');
    expect(loggedOut, isTrue);
    expect(store.auth.currentStaff, isNull);
  });

  testWidgets(
    'first Operator login opens dashboard and password change remains voluntary',
    (tester) async {
      await signIn(changePassword: false);
      expect(store.auth.currentStaff!.passwordChangeRequired, isFalse);
      // MillApp owns and closes this backend when it is unmounted.
      appOwnsBackend = true;
      await tester.pumpWidget(MillApp(openBackend: () async => store));
      await tester.pumpAndSettle();
      expect(find.text('Set a new password to continue.'), findsNothing);
      expect(find.text('Machine Operations'), findsOneWidget);
      await tester.tap(find.byTooltip('Profile'));
      await tester.pumpAndSettle();
      await tap(tester, 'Change Password');
      await tester.enterText(
        field('Current password'),
        credentials['password'] as String,
      );
      await tester.enterText(field('New password'), 'FirstOperator!2026');
      await tester.enterText(field('Confirm password'), 'FirstOperator!2026');
      await tap(tester, 'Change Password');
      expect(store.auth.currentStaff!.passwordChangeRequired, isFalse);
      expect(find.text('Machine Operations'), findsOneWidget);
      expect(find.text('Production Entry'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
