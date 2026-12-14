import 'dart:typed_data';

import '../../core/auth.dart';
import 'operator_photo_native.dart'
    if (dart.library.js_interop) 'operator_photo_web.dart'
    as platform;

Future<Uint8List?> pickOperatorPhoto() =>
    _validated(platform.pickOperatorPhoto());
Future<Uint8List?> captureOperatorPhoto() =>
    _validated(platform.captureOperatorPhoto());

Future<Uint8List?> _validated(Future<Uint8List?> photo) async {
  final bytes = await photo;
  if (bytes == null) return null;
  final png =
      bytes.length >= 8 &&
      bytes[0] == 137 &&
      bytes[1] == 80 &&
      bytes[2] == 78 &&
      bytes[3] == 71 &&
      bytes[4] == 13 &&
      bytes[5] == 10 &&
      bytes[6] == 26 &&
      bytes[7] == 10;
  final jpeg =
      bytes.length >= 3 &&
      bytes[0] == 255 &&
      bytes[1] == 216 &&
      bytes[2] == 255;
  if (bytes.length > 2 * 1024 * 1024 || (!png && !jpeg)) {
    throw const MillError('Choose a PNG or JPEG photo up to 2 MB.');
  }
  return bytes;
}
