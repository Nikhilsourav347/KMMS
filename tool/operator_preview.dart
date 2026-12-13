// Isolated review entry point. This file never opens the company's Supabase.
import 'package:flutter/material.dart';
import 'package:ukm/app/startup.dart';

import 'operator_preview_backend.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final backend = await LocalOperatorPreview.open();
  runApp(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Banner(
        message: bool.fromEnvironment('KMMS_HOSTED_PREVIEW')
            ? 'SAMPLE PREVIEW'
            : 'LOCAL REVIEW',
        location: BannerLocation.topEnd,
        child: MillApp(openBackend: () async => backend),
      ),
    ),
  );
}
