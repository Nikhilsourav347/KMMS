import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ukm/core/domain.dart';
import 'package:ukm/core/repository.dart';
import 'package:ukm/core/theme.dart';
import 'package:ukm/features/authentication/authentication.dart';
import 'package:ukm/features/operators/operators.dart';
import 'package:ukm/features/reports/reports.dart';

import '../tool/operator_preview_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final loader = FontLoader('Mill Roboto')
      ..addFont(rootBundle.load('assets/fonts/roboto-regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/roboto-bold.ttf'));
    await loader.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  for (final width in [320, 375, 390, 430, 768, 1280]) {
    for (final brightness in Brightness.values) {
      testWidgets('affected layouts fit $width px in ${brightness.name}', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width.toDouble(), 960);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        SharedPreferences.setMockInitialValues({});
        final store = await LocalOperatorPreview.open(watch: false);
        addTearDown(store.close);
        const captureKey = ValueKey('layout-capture');
        Future<void> show(Widget screen) async {
          await tester.pumpWidget(
            ProviderScope(
              key: UniqueKey(),
              overrides: [millDataProvider.overrideWithValue(store)],
              child: RepaintBoundary(
                key: captureKey,
                child: MaterialApp(
                  theme: millTheme(brightness),
                  home: screen,
                  debugShowCheckedModeBanner: false,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        Future<void> capture(String name) async {
          await tester.runAsync(() async {
            final directory = Platform.environment['UKM_UI_QA_DIR'];
            if (directory == null) return;
            await Directory(directory).create(recursive: true);
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(captureKey),
            );
            final image = await boundary.toImage();
            final bytes = await image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            await File(
              '$directory/$name-$width-${brightness.name}.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
            image.dispose();
          });
        }

        Future<void> tap(String label) async {
          await tester.ensureVisible(find.text(label).last);
          await tester.tap(find.text(label).last);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        await show(LoginScreen(auth: store.auth, onTheme: (_) {}));
        final sizes = [
          for (final role in [
            StaffRole.manager,
            StaffRole.admin,
            StaffRole.operator,
          ])
            tester.getSize(find.byKey(ValueKey('login-role-${role.name}'))),
        ];
        for (final size in sizes) {
          expect(size, sizes.first);
        }
        for (final role in ['Admin Login', 'Manager Login', 'Operator Login']) {
          await tap(role);
          expect(find.text(role), findsOneWidget);
        }
        await capture('login');
        await store.auth.signIn(
          'manager@example.invalid',
          'LocalManager!2026',
          role: StaffRole.manager,
        );
        final credentials = await store.createOperator(
          name: 'Sample Operator With A Longer Name',
          phone: '9876543210',
        );
        final window = ShiftWindow.at(DateTime.now());
        await store.assignOperator(
          operatorId: credentials['operator_id'] as String,
          machineId: 1,
          programId: 'local-program-26',
          date: window.date,
          shift: window.shift,
        );
        await show(
          const Scaffold(
            body: OperatorManagementScreen(role: StaffRole.manager),
          ),
        );
        final rectangles = [
          for (var i = 0; i < 4; i++)
            tester.getRect(find.byKey(ValueKey('operator-section-$i'))),
        ];
        for (final rectangle in rectangles) {
          expect(rectangle.left, greaterThanOrEqualTo(0));
          expect(rectangle.right, lessThanOrEqualTo(width));
          expect(rectangle.width, closeTo(rectangles.first.width, .1));
          expect(rectangle.height, closeTo(rectangles.first.height, .1));
        }
        if (width < 920) {
          expect(rectangles[0].top, rectangles[1].top);
          expect(rectangles[2].top, rectangles[3].top);
          expect(rectangles[2].top, greaterThan(rectangles[0].bottom));
        } else {
          expect(rectangles.map((rect) => rect.top).toSet(), hasLength(1));
        }
        await capture('management');
        for (final label in [
          'Operators',
          'Production Approvals',
          'Approval History',
          'Assignments',
        ]) {
          await tap(label);
        }
        await show(const Scaffold(body: ReportsScreen()));
        expect(find.text('All Parties'), findsOneWidget);
        await capture('report-filters');
        await tap('Generate Report');
        expect(find.text('Generate PDF'), findsOneWidget);
        await tester.ensureVisible(find.text('TOTAL PRODUCTION'));
        await tester.pumpAndSettle();
        await capture('report-details');
        expect(tester.takeException(), isNull);
        await store.auth.signIn(
          credentials['login'] as String,
          credentials['password'] as String,
          role: StaffRole.operator,
        );
        await store.auth.changePassword(
          credentials['password'] as String,
          'ResponsiveOperator!2026',
        );
        await show(
          OperatorDashboard(
            staff: store.auth.currentStaff!,
            logout: store.auth.signOut,
            theme: ThemeMode.light,
            onTheme: (_) {},
          ),
        );
        await capture('operator-home');
        await tap('Production Entry');
        await tap('Assigned Machines');
        await tap('DIA 26');
        await tap('Add Roll');
        final weight = find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.decoration?.labelText == 'Roll Weight (kg)',
        );
        await tester.enterText(weight, '25.125');
        await tap('Save Roll');
        await capture('operator-job');
        await tester.ensureVisible(find.text('Submit for Manager Approval'));
        await tester.pumpAndSettle();
        await capture('operator-rolls');
        expect(find.text('25.125'), findsOneWidget);
        await tap('Submit for Manager Approval');
        await store.auth.signIn(
          'manager@example.invalid',
          'LocalManager!2026',
          role: StaffRole.manager,
        );
        await show(
          const Scaffold(
            body: OperatorManagementScreen(role: StaffRole.manager),
          ),
        );
        await tap('Production Approvals');
        expect(
          find.text('Cumulative Production Before Approval'),
          findsOneWidget,
        );
        await capture('session-approval');
        await tap('View Roll Details');
        await capture('session-roll-details');
        await store.auth.signIn(
          'admin@example.invalid',
          'LocalAdmin!2026',
          role: StaffRole.admin,
        );
        await show(
          const Scaffold(body: OperatorManagementScreen(role: StaffRole.admin)),
        );
        expect(find.text('Live Operator Assignments'), findsOneWidget);
        expect(find.text('End Session'), findsNothing);
        await capture('admin-live-operators');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      });
    }
  }
}
