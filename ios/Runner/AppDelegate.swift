import Flutter
import UIKit
import AVFoundation

@main
@objc class AppDelegate: FlutterAppDelegate, UIDocumentPickerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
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
        guard call.method == "pick" || call.method == "capture" else { result(FlutterMethodNotImplemented); return }
        guard self.photoResult == nil else {
          result(FlutterError(code: "busy", message: "A photo selection is already open.", details: nil))
          return
        }
        self.photoResult = result
        if call.method == "capture" {
          guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            self.photoResult = nil
            result(FlutterError(code: "camera", message: "Camera capture is unavailable on this device.", details: nil))
            return
          }
          AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async {
              guard granted else {
                self.photoResult = nil
                result(FlutterError(code: "permission", message: "Camera permission was denied. Allow camera access in Settings and try again.", details: nil))
                return
              }
              let camera = UIImagePickerController()
              camera.sourceType = .camera
              camera.mediaTypes = ["public.image"]
              camera.delegate = self
              controller.present(camera, animated: true)
            }
          }
          return
        }
        let picker = UIDocumentPickerViewController(documentTypes: ["public.jpeg", "public.png"], in: .import)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        controller.present(picker, animated: true)
      }
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
    picker.dismiss(animated: true)
    photoResult?(nil)
    photoResult = nil
  }

  func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
    picker.dismiss(animated: true)
    let result = photoResult
    photoResult = nil
    guard let image = info[.originalImage] as? UIImage else {
      result?(FlutterError(code: "camera", message: "The camera did not return a photo.", details: nil))
      return
    }
    let scale = min(1, 1200 / max(image.size.width, image.size.height))
    let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
      image.draw(in: CGRect(origin: .zero, size: size))
    }
    guard let data = resized.jpegData(compressionQuality: 0.85) else {
      result?(FlutterError(code: "camera", message: "The camera photo could not be saved.", details: nil))
      return
    }
    result?(FlutterStandardTypedData(bytes: data))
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
