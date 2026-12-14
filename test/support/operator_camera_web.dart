import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;
import 'package:ukm/core/auth.dart';
import 'package:ukm/features/operators/operator_photo.dart';

void cameraTests() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final devices = web.window.navigator.mediaDevices;
  late JSFunction original;
  late web.MediaStream stream;
  Timer? frames;

  Future<void> until(bool Function() ready) async {
    for (var i = 0; i < 200 && !ready(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(ready(), isTrue, reason: 'Camera control did not become ready.');
  }

  web.HTMLButtonElement button(String text) {
    final buttons = web.document.querySelectorAll('#operator-camera button');
    for (var index = 0; index < buttons.length; index++) {
      final element = buttons.item(index) as web.HTMLButtonElement;
      if (element.textContent == text) return element;
    }
    throw StateError('Camera button is missing: $text');
  }

  setUp(() {
    original = devices.getProperty<JSFunction>('getUserMedia'.toJS);
    final canvas = web.HTMLCanvasElement()
      ..width = 320
      ..height = 240;
    final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;
    context.fillStyle = '#fff8e8'.toJS;
    context.fillRect(0, 0, 320, 240);
    stream = canvas.captureStream(10);
    frames = Timer.periodic(
      const Duration(milliseconds: 50),
      (_) => context.fillRect(0, 0, 320, 240),
    );
    devices.setProperty(
      'getUserMedia'.toJS,
      ((web.MediaStreamConstraints constraints) {
        expect(constraints.audio.dartify(), false);
        return Future<web.MediaStream>.value(stream).toJS;
      }).toJS,
    );
  });
  tearDown(() {
    devices.setProperty('getUserMedia'.toJS, original);
    frames?.cancel();
    for (final track in stream.getTracks().toDart) {
      track.stop();
    }
  });

  test(
    'camera preview, retake and JPEG capture never open a gallery and stop the stream',
    () async {
      final pending = captureOperatorPhoto();
      await until(() => !button('Take Photo').disabled);
      expect(
        web.document.querySelector('#operator-camera input[type=file]'),
        isNull,
      );
      button('Take Photo').click();
      await until(() => button('Use Photo').style.display != 'none');
      expect(web.document.querySelector('#operator-camera canvas'), isNotNull);
      button('Retake Photo').click();
      await until(() => button('Take Photo').style.display != 'none');
      button('Take Photo').click();
      await until(() => button('Use Photo').style.display != 'none');
      button('Use Photo').click();
      final bytes = await pending;
      expect(bytes!.take(3), [255, 216, 255]);
      expect(bytes.length, lessThanOrEqualTo(2 * 1024 * 1024));
      expect(web.document.querySelector('#operator-camera'), isNull);
      expect(stream.getVideoTracks().toDart.single.readyState, 'ended');
    },
  );

  test(
    'camera denial is meaningful and never falls back to a file picker',
    () async {
      devices.setProperty(
        'getUserMedia'.toJS,
        ((web.MediaStreamConstraints _) => JSPromise<web.MediaStream>(
          ((JSFunction resolve, JSFunction reject) {
            reject.callAsFunction(
              null,
              web.DOMException('Denied', 'NotAllowedError'),
            );
          }).toJS,
        )).toJS,
      );
      await expectLater(
        captureOperatorPhoto(),
        throwsA(
          isA<MillError>().having(
            (error) => error.message,
            'message',
            contains('permission'),
          ),
        ),
      );
      expect(web.document.querySelector('#operator-camera'), isNull);
      expect(web.document.querySelector('input[type=file]'), isNull);
    },
  );

  test(
    'unsupported camera reports availability without opening a gallery',
    () async {
      devices.setProperty('getUserMedia'.toJS, null);
      await expectLater(
        captureOperatorPhoto(),
        throwsA(
          isA<MillError>().having(
            (error) => error.message,
            'message',
            contains('unavailable'),
          ),
        ),
      );
      expect(web.document.querySelector('#operator-camera'), isNull);
    },
  );

  test(
    'cancelling a pending permission prompt stops a later camera stream',
    () async {
      final permission = Completer<web.MediaStream>();
      devices.setProperty(
        'getUserMedia'.toJS,
        ((web.MediaStreamConstraints _) => permission.future.toJS).toJS,
      );
      final pending = captureOperatorPhoto();
      button('Cancel').click();
      expect(await pending, isNull);
      permission.complete(stream);
      await until(
        () => stream.getVideoTracks().toDart.single.readyState == 'ended',
      );
      expect(web.document.querySelector('#operator-camera'), isNull);
    },
  );
}
