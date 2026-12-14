import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../../core/auth.dart';

// A camera stream is intentional: file-input capture is only a browser hint
// and can still offer a photo library on some devices.
Future<Uint8List?> captureOperatorPhoto() async {
  final devices = web.window.navigator.getProperty<JSAny?>('mediaDevices'.toJS);
  if (!web.window.isSecureContext ||
      devices.isUndefinedOrNull ||
      (devices as JSObject)
          .getProperty<JSAny?>('getUserMedia'.toJS)
          .isUndefinedOrNull) {
    throw const MillError(
      'Camera-only capture is unavailable in this browser. Use a supported browser with camera access.',
    );
  }
  final result = Completer<Uint8List?>();
  web.MediaStream? stream;
  Uint8List? photo;
  final overlay = web.HTMLDivElement()
    ..id = 'operator-camera'
    ..setAttribute('role', 'dialog')
    ..setAttribute('aria-modal', 'true')
    ..setAttribute('aria-label', 'Operator camera')
    ..style.cssText =
        'position:fixed;inset:0;z-index:2147483647;background:#fff8e8;color:#102d49;padding:20px;box-sizing:border-box;overflow:auto;display:flex;flex-direction:column;align-items:center;gap:14px;font:16px sans-serif;';
  final heading = web.HTMLHeadingElement.h2()..textContent = 'Operator Photo';
  final status = web.HTMLParagraphElement()
    ..textContent = 'Allow camera access to take a photo.';
  final video = web.HTMLVideoElement()
    ..autoplay = true
    ..muted = true
    ..playsInline = true
    ..style.cssText =
        'width:100%;max-width:520px;max-height:65vh;object-fit:contain;background:#102d49;border-radius:16px;';
  final canvas = web.HTMLCanvasElement()
    ..style.cssText =
        'display:none;width:100%;max-width:520px;max-height:65vh;object-fit:contain;border-radius:16px;';
  web.HTMLButtonElement button(String label) => web.HTMLButtonElement()
    ..type = 'button'
    ..textContent = label
    ..style.cssText =
        'padding:12px 18px;border-radius:12px;border:1px solid #102d49;background:#102d49;color:#fff8e8;font:inherit;cursor:pointer;';
  final take = button('Take Photo')..disabled = true;
  final retake = button('Retake Photo')..style.display = 'none';
  final use = button('Use Photo')..style.display = 'none';
  final cancel = button('Cancel');
  final controls = web.HTMLDivElement()
    ..style.cssText =
        'display:flex;flex-wrap:wrap;justify-content:center;gap:12px;';
  controls.append(take);
  controls.append(retake);
  controls.append(use);
  controls.append(cancel);
  for (final element in [heading, status, video, canvas, controls]) {
    overlay.append(element);
  }
  final previousOverflow = web.document.body!.style.overflow;
  web.document.body!.style.overflow = 'hidden';
  web.document.body!.append(overlay);
  void close() {
    if (!result.isCompleted) result.complete(null);
  }

  final onPageHide = ((web.Event _) => close()).toJS;
  web.window.addEventListener('pagehide', onPageHide);
  cancel.addEventListener('click', ((web.Event _) => close()).toJS);
  take.addEventListener(
    'click',
    ((web.Event _) {
      unawaited(() async {
        if (video.videoWidth == 0 || video.videoHeight == 0) return;
        take.disabled = true;
        try {
          final scale =
              1200 /
              (video.videoWidth > video.videoHeight
                  ? video.videoWidth
                  : video.videoHeight);
          final ratio = scale < 1 ? scale : 1.0;
          canvas.width = (video.videoWidth * ratio).round();
          canvas.height = (video.videoHeight * ratio).round();
          (canvas.getContext('2d') as web.CanvasRenderingContext2D).drawImage(
            video,
            0,
            0,
            canvas.width,
            canvas.height,
          );
          final blob = Completer<web.Blob?>();
          canvas.toBlob(
            ((web.Blob? value) => blob.complete(value)).toJS,
            'image/jpeg',
            0.85.toJS,
          );
          final captured = await blob.future;
          if (captured == null) throw StateError('Missing camera image.');
          photo = (await captured.arrayBuffer().toDart).toDart.asUint8List();
          if (result.isCompleted) return;
          video.pause();
          video.style.display = 'none';
          canvas.style.display = 'block';
          take.style.display = 'none';
          retake.style.display = '';
          use.style.display = '';
          status.textContent = 'Preview the photo, then use it or retake it.';
        } catch (_) {
          status.textContent = 'The photo could not be captured. Try again.';
        } finally {
          take.disabled = false;
        }
      }());
    }).toJS,
  );
  retake.addEventListener(
    'click',
    ((web.Event _) {
      photo = null;
      canvas.style.display = 'none';
      video.style.display = '';
      take.style.display = '';
      retake.style.display = 'none';
      use.style.display = 'none';
      status.textContent = 'Position the operator in the camera preview.';
      unawaited(
        video.play().toDart.catchError((Object _) {
          if (!result.isCompleted) {
            result.completeError(
              const MillError(
                'The camera could not restart. Allow camera access and try again.',
              ),
            );
          }
          return null;
        }),
      );
    }).toJS,
  );
  use.addEventListener(
    'click',
    ((web.Event _) {
      if (!result.isCompleted && photo != null) result.complete(photo);
    }).toJS,
  );
  unawaited(() async {
    try {
      final opened = await (devices as web.MediaDevices)
          .getUserMedia(
            web.MediaStreamConstraints(
              audio: false.toJS,
              video: web.MediaTrackConstraints(facingMode: 'user'.toJS),
            ),
          )
          .toDart;
      if (result.isCompleted) {
        for (final track in opened.getTracks().toDart) {
          track.stop();
        }
        return;
      }
      stream = opened;
      video.srcObject = opened;
      await video.play().toDart.timeout(const Duration(seconds: 15));
      if (!result.isCompleted) {
        take.disabled = false;
        status.textContent = 'Position the operator in the camera preview.';
      }
    } catch (_) {
      if (!result.isCompleted) {
        result.completeError(
          const MillError(
            'Camera access was denied or is unavailable. Allow camera permission in browser settings and try again.',
          ),
        );
      }
    }
  }());
  try {
    return await result.future;
  } finally {
    if (stream != null) {
      for (final track in stream!.getTracks().toDart) {
        track.stop();
      }
    }
    video.srcObject = null;
    overlay.remove();
    web.document.body!.style.overflow = previousOverflow;
    web.window.removeEventListener('pagehide', onPageHide);
  }
}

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
