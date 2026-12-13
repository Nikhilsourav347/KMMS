// Isolated review entry point. This file never opens the company's Supabase.
import 'package:flutter/material.dart';
import 'package:ukm/app/startup.dart';

import 'operator_preview_backend.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final backend = await LocalOperatorPreview.open();
  final app = MillApp(openBackend: () async => backend);
  runApp(
    Directionality(
      textDirection: TextDirection.ltr,
      child: const bool.fromEnvironment('KMMS_HOSTED_PREVIEW')
          ? Column(
              children: [
                const ColoredBox(
                  color: Color(0xFF264F85),
                  child: SizedBox(
                    width: double.infinity,
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 4),
                      child: Text(
                        'SAMPLE PREVIEW · Isolated browser data',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ),
                ),
                Expanded(child: app),
              ],
            )
          : Banner(
              message: 'LOCAL REVIEW',
              location: BannerLocation.topEnd,
              child: app,
            ),
    ),
  );
}
