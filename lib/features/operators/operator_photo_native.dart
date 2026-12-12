import 'package:flutter/services.dart';

import '../../core/auth.dart';

Future<Uint8List?> pickOperatorPhoto() async {
  try {
    return await const MethodChannel(
      'ukm/operator-photo',
    ).invokeMethod<Uint8List>('pick');
  } on MissingPluginException {
    throw const MillError(
      'Choose a photo using the browser, Android or iPhone app.',
    );
  } on PlatformException catch (error) {
    throw MillError(error.message ?? 'The photo could not be opened.');
  }
}
