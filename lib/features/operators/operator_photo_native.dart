import 'package:flutter/services.dart';

import '../../core/auth.dart';

Future<Uint8List?> pickOperatorPhoto() async {
  return _photo('pick');
}

Future<Uint8List?> captureOperatorPhoto() => _photo('capture');

Future<Uint8List?> _photo(String method) async {
  try {
    return await const MethodChannel(
      'ukm/operator-photo',
    ).invokeMethod<Uint8List>(method);
  } on MissingPluginException {
    throw const MillError(
      'Choose a photo using the browser, Android or iPhone app.',
    );
  } on PlatformException catch (error) {
    throw MillError(error.message ?? 'The photo could not be opened.');
  }
}
