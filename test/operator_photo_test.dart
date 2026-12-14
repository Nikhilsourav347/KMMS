import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ukm/core/auth.dart';
import 'package:ukm/features/operators/operator_photo.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('ukm/operator-photo');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('cancelled photo selection returns no image', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await pickOperatorPhoto(), isNull);
  });

  test(
    'camera capture uses the camera-only native method and handles denied permission',
    () async {
      String? method;
      messenger.setMockMethodCallHandler(channel, (call) async {
        method = call.method;
        return Uint8List.fromList([255, 216, 255, 224]);
      });
      expect(await captureOperatorPhoto(), isNotNull);
      expect(method, 'capture');
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(
          code: 'permission',
          message: 'Camera permission denied.',
        ),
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
    },
  );

  test('photo picker accepts PNG and JPEG bytes', () async {
    for (final signature in [
      [137, 80, 78, 71, 13, 10, 26, 10],
      [255, 216, 255, 224],
    ]) {
      final bytes = Uint8List.fromList(signature);
      messenger.setMockMethodCallHandler(channel, (_) async => bytes);
      expect(await pickOperatorPhoto(), bytes);
    }
  });

  test(
    'photo picker rejects nonimages and images above the storage limit',
    () async {
      for (final bytes in [
        Uint8List.fromList([1, 2, 3]),
        Uint8List(2 * 1024 * 1024 + 1),
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => bytes);
        await expectLater(pickOperatorPhoto(), throwsA(isA<MillError>()));
      }
    },
  );
}
