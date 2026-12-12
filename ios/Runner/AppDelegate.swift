import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, UIDocumentPickerDelegate {
  private var photoResult: FlutterResult?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let controller = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(name: "ukm/operator-photo", binaryMessenger: controller.binaryMessenger)
      channel.setMethodCallHandler { [weak self] call, result in
        guard let self = self else { return }
        guard call.method == "pick" else { result(FlutterMethodNotImplemented); return }
        guard self.photoResult == nil else {
          result(FlutterError(code: "busy", message: "A photo selection is already open.", details: nil))
          return
        }
        self.photoResult = result
        let picker = UIDocumentPickerViewController(documentTypes: ["public.jpeg", "public.png"], in: .import)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        controller.present(picker, animated: true)
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    photoResult?(nil)
    photoResult = nil
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    let result = photoResult
    photoResult = nil
    guard let url = urls.first else { result?(nil); return }
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    do {
      let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size <= 2 * 1024 * 1024 else {
        result?(FlutterError(code: "photo", message: "Choose a photo up to 2 MB.", details: nil))
        return
      }
      result?(FlutterStandardTypedData(bytes: try Data(contentsOf: url)))
    } catch {
      result?(FlutterError(code: "photo", message: "The photo could not be opened.", details: nil))
    }
  }
}
