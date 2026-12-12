import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../../core/auth.dart';

Future<Uint8List?> pickOperatorPhoto() async {
  final result = Completer<Uint8List?>();
  final input = web.HTMLInputElement()
    ..type = 'file'
    ..accept = 'image/jpeg,image/png';
  input.style.display = 'none';
  Future<void> readSelection() async {
    try {
      final file = input.files?.item(0);
      if (file == null) {
        result.complete(null);
      } else if (file.size > 2 * 1024 * 1024) {
        result.completeError(
          const MillError('Choose a PNG or JPEG photo up to 2 MB.'),
        );
      } else {
        final buffer = await file.arrayBuffer().toDart;
        result.complete(buffer.toDart.asUint8List());
      }
    } catch (_) {
      if (!result.isCompleted) {
        result.completeError(const MillError('The photo could not be opened.'));
      }
    } finally {
      input.remove();
    }
  }

  input.addEventListener(
    'change',
    ((web.Event event) {
      unawaited(readSelection());
    }).toJS,
  );
  input.addEventListener(
    'cancel',
    ((web.Event event) {
      if (!result.isCompleted) result.complete(null);
      input.remove();
    }).toJS,
  );
  web.document.body!.append(input);
  input.click();
  return result.future;
}
