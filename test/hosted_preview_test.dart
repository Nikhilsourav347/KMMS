import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../tool/operator_preview.dart' as preview;

void main() {
  testWidgets(
    'hosted notice leaves appearance and profile accessible on mobile and desktop',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 960);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      await preview.main();
      await tester.pumpAndSettle();
      final notice = find.text('SAMPLE PREVIEW · Isolated browser data');
      expect(notice, findsOneWidget);
      for (final width in [320.0, 1280.0]) {
        tester.view.physicalSize = Size(width, 960);
        await tester.pumpAndSettle();
        expect(
          tester.getRect(notice).bottom,
          lessThan(tester.getRect(find.byTooltip('Appearance')).top),
        );
      }
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.first, 'manager@example.invalid');
      await tester.enterText(fields.last, 'LocalManager!2026');
      final login = find.byKey(const ValueKey('sign-in-action'));
      await tester.ensureVisible(login);
      await tester.tap(login);
      await tester.pumpAndSettle();
      expect(find.text('Machine Operations'), findsOneWidget);
      for (final width in [320.0, 1280.0]) {
        tester.view.physicalSize = Size(width, 960);
        await tester.pumpAndSettle();
        expect(
          tester.getRect(notice).bottom,
          lessThan(tester.getRect(find.byTooltip('Profile')).top),
        );
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
    skip: !const bool.fromEnvironment('KMMS_HOSTED_PREVIEW'),
  );
}
