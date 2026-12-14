import 'support/operator_camera_stub.dart'
    if (dart.library.js_interop) 'support/operator_camera_web.dart'
    as platform;

void main() => platform.cameraTests();
