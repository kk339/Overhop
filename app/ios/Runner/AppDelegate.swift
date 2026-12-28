import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var activeDocumentController: UIDocumentInteractionController?
  private var activeQrResult: FlutterResult?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()
    registerFileActionsChannel(messenger: messenger)
    registerQrScannerChannel(messenger: messenger)
  }

  // MARK: - Top ViewController Lookup (UIScene-safe)

  private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
    let window =
      scenes
      .first(where: { $0.activationState == .foregroundActive })?
      .windows
      .first(where: { $0.isKeyWindow })
      ?? scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow })
      ?? scenes.flatMap { $0.windows }.first
    var top = window?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  // MARK: - overhop/file_actions

  private func registerFileActionsChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "overhop/file_actions",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "unavailable", message: "AppDelegate released", details: nil))
        return
      }
      let args = call.arguments as? [String: Any]
      switch call.method {
      case "share":
        self.handleShare(path: args?["path"] as? String, result: result)
      case "open":
        self.handleOpen(path: args?["path"] as? String, result: result)
      case "exists":
        if let path = args?["path"] as? String, !path.isEmpty {
          result(FileManager.default.fileExists(atPath: path))
        } else {
          result(false)
        }
      case "videoThumbnail":
        self.handleVideoThumbnail(
          path: args?["path"] as? String,
          maxBytes: args?["maxBytes"] as? Int,
          result: result
        )
      case "openIosDocumentsFolder":
        self.handleOpenDocumentsFolder(result: result)
      case "setKeepScreenOn":
        let enabled = (args?["enabled"] as? Bool) ?? false
        DispatchQueue.main.async {
          UIApplication.shared.isIdleTimerDisabled = enabled
          result(true)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func handleShare(path: String?, result: @escaping FlutterResult) {
    guard let path = path, !path.isEmpty else {
      result(FlutterError(code: "share_bad_args", message: "no path to share", details: nil))
      return
    }
    guard FileManager.default.fileExists(atPath: path) else {
      result(FlutterError(code: "share_missing", message: "file not found: \(path)", details: nil))
      return
    }
    let url = URL(fileURLWithPath: path)
    DispatchQueue.main.async { [weak self] in
      guard let presenter = self?.topViewController() else {
        result(FlutterError(code: "share_failed", message: "no active view controller", details: nil))
        return
      }
      let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      if let popover = sheet.popoverPresentationController {
        popover.sourceView = presenter.view
        popover.sourceRect = CGRect(
          x: presenter.view.bounds.midX,
          y: presenter.view.bounds.midY,
          width: 1,
          height: 1
        )
        popover.permittedArrowDirections = []
      }
      presenter.present(sheet, animated: true) {
        result(nil)
      }
    }
  }

  private func handleOpen(path: String?, result: @escaping FlutterResult) {
    guard let path = path, !path.isEmpty else {
      result(FlutterError(code: "open_bad_args", message: "no path to open", details: nil))
      return
    }
    guard FileManager.default.fileExists(atPath: path) else {
      result(FlutterError(code: "open_missing", message: "file not found: \(path)", details: nil))
      return
    }
    let url = URL(fileURLWithPath: path)
    DispatchQueue.main.async { [weak self] in
      guard let self = self, let presenter = self.topViewController() else {
        result(FlutterError(code: "open_failed", message: "no active view controller", details: nil))
        return
      }
      let docController = UIDocumentInteractionController(url: url)
      docController.delegate = self
      self.activeDocumentController = docController
      if docController.presentPreview(animated: true) {
        result(nil)
        return
      }
      let rect = CGRect(
        x: presenter.view.bounds.midX,
        y: presenter.view.bounds.midY,
        width: 1,
        height: 1
      )
      if docController.presentOptionsMenu(from: rect, in: presenter.view, animated: true) {
        result(nil)
        return
      }
      self.handleShare(path: path, result: result)
    }
  }

  private func handleOpenDocumentsFolder(result: @escaping FlutterResult) {
    guard let docsUrl = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    else {
      result(["result": "no_directory"])
      return
    }
    var components = URLComponents(url: docsUrl, resolvingAgainstBaseURL: false)
    components?.scheme = "shareddocuments"
    guard let sharedUrl = components?.url else {
      result(["result": "failed", "reason": "invalid documents url"])
      return
    }
    DispatchQueue.main.async {
      UIApplication.shared.open(sharedUrl, options: [:]) { success in
        result(["result": success ? "opened" : "no_app"])
      }
    }
  }

  private func handleVideoThumbnail(
    path: String?,
    maxBytes: Int?,
    result: @escaping FlutterResult
  ) {
    guard let path = path, !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
      result(nil)
      return
    }
    let limit = maxBytes ?? (512 * 1024)
    DispatchQueue.global(qos: .userInitiated).async {
      let asset = AVURLAsset(url: URL(fileURLWithPath: path))
      let generator = AVAssetImageGenerator(asset: asset)
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: 512, height: 512)
      let time = CMTime(seconds: 0.2, preferredTimescale: 600)
      do {
        let cgImage = try generator.copyCGImage(at: time, actualTime: nil)
        let image = UIImage(cgImage: cgImage)
        var quality: CGFloat = 0.78
        var data = image.jpegData(compressionQuality: quality)
        while let current = data, current.count > limit, quality > 0.25 {
          quality -= 0.15
          data = image.jpegData(compressionQuality: quality)
        }
        DispatchQueue.main.async {
          if let bytes = data, bytes.count <= limit {
            result(FlutterStandardTypedData(bytes: bytes))
          } else {
            result(nil)
          }
        }
      } catch {
        DispatchQueue.main.async {
          result(nil)
        }
      }
    }
  }

  // MARK: - overhop/qr_scanner

  private func registerQrScannerChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "overhop/qr_scanner",
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(["status": "error", "message": "AppDelegate released"])
        return
      }
      if call.method == "scanQrCode" {
        self.handleScanQrCode(result: result)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func handleScanQrCode(result: @escaping FlutterResult) {
    if activeQrResult != nil {
      result(["status": "busy"])
      return
    }
    let status = AVCaptureDevice.authorizationStatus(for: .video)
    switch status {
    case .authorized:
      presentQrScanner(result: result)
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
        DispatchQueue.main.async {
          if granted {
            self?.presentQrScanner(result: result)
          } else {
            result(["status": "denied"])
          }
        }
      }
    default:
      result(["status": "denied"])
    }
  }

  private func presentQrScanner(result: @escaping FlutterResult) {
    DispatchQueue.main.async { [weak self] in
      guard let self = self, let presenter = self.topViewController() else {
        result(["status": "error", "message": "无法打开扫码界面"])
        return
      }
      self.activeQrResult = result
      let scanner = OverhopQrScannerViewController { [weak self] payload in
        guard let self = self else { return }
        let pending = self.activeQrResult
        self.activeQrResult = nil
        pending?(payload)
      }
      scanner.modalPresentationStyle = .fullScreen
      presenter.present(scanner, animated: true)
    }
  }
}

extension AppDelegate: UIDocumentInteractionControllerDelegate {
  func documentInteractionControllerViewControllerForPreview(
    _ controller: UIDocumentInteractionController
  ) -> UIViewController {
    return topViewController() ?? UIViewController()
  }
}

// MARK: - Built-in Zero-Dependency iOS QR Scanner

private final class OverhopQrScannerViewController: UIViewController,
  AVCaptureMetadataOutputObjectsDelegate
{
  private let onFinish: ([String: Any]) -> Void
  private let captureSession = AVCaptureSession()
  private var previewLayer: AVCaptureVideoPreviewLayer?
  private var finished = false
  private var torchOn = false
  private let torchButton = UIButton(type: .system)

  init(onFinish: @escaping ([String: Any]) -> Void) {
    self.onFinish = onFinish
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    setupCamera()
    setupOverlay()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    previewLayer?.frame = view.bounds
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    stopSession()
  }

  private func setupCamera() {
    guard let videoDevice = AVCaptureDevice.default(for: .video) else {
      finish(with: ["status": "error", "message": "未检测到可用摄像头"])
      return
    }
    do {
      let input = try AVCaptureDeviceInput(device: videoDevice)
      guard captureSession.canAddInput(input) else {
        finish(with: ["status": "error", "message": "无法初始化摄像头输入"])
        return
      }
      captureSession.addInput(input)

      let metadataOutput = AVCaptureMetadataOutput()
      guard captureSession.canAddOutput(metadataOutput) else {
        finish(with: ["status": "error", "message": "无法初始化二维码识别"])
        return
      }
      captureSession.addOutput(metadataOutput)
      metadataOutput.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
      metadataOutput.metadataObjectTypes = [.qr]

      let preview = AVCaptureVideoPreviewLayer(session: captureSession)
      preview.videoGravity = .resizeAspectFill
      preview.frame = view.bounds
      view.layer.addSublayer(preview)
      previewLayer = preview

      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        self?.captureSession.startRunning()
      }
    } catch {
      finish(with: ["status": "error", "message": error.localizedDescription])
    }
  }

  private func setupOverlay() {
    let closeButton = UIButton(type: .system)
    closeButton.setTitle("关闭", for: .normal)
    closeButton.setTitleColor(.white, for: .normal)
    closeButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
    closeButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
    closeButton.layer.cornerRadius = 18
    closeButton.contentEdgeInsets = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
    closeButton.translatesAutoresizingMaskIntoConstraints = false
    closeButton.addTarget(self, action: #selector(onCloseTapped), for: .touchUpInside)
    view.addSubview(closeButton)

    torchButton.setTitle("手电筒", for: .normal)
    torchButton.setTitleColor(.white, for: .normal)
    torchButton.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
    torchButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
    torchButton.layer.cornerRadius = 18
    torchButton.contentEdgeInsets = UIEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
    torchButton.translatesAutoresizingMaskIntoConstraints = false
    torchButton.addTarget(self, action: #selector(onTorchTapped), for: .touchUpInside)
    view.addSubview(torchButton)

    let frameView = UIView()
    frameView.layer.borderColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 0.95).cgColor
    frameView.layer.borderWidth = 2.5
    frameView.layer.cornerRadius = 18
    frameView.isUserInteractionEnabled = false
    frameView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(frameView)

    let hintLabel = UILabel()
    hintLabel.text = "对准另一台设备的 Overhop 二维码"
    hintLabel.textColor = .white
    hintLabel.font = .systemFont(ofSize: 14, weight: .medium)
    hintLabel.textAlignment = .center
    hintLabel.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(hintLabel)

    NSLayoutConstraint.activate([
      closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
      closeButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
      torchButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
      torchButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
      frameView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      frameView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
      frameView.widthAnchor.constraint(equalToConstant: 240),
      frameView.heightAnchor.constraint(equalToConstant: 240),
      hintLabel.topAnchor.constraint(equalTo: frameView.bottomAnchor, constant: 24),
      hintLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
    ])
  }

  @objc private func onCloseTapped() {
    finish(with: ["status": "canceled"])
  }

  @objc private func onTorchTapped() {
    guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
    do {
      try device.lockForConfiguration()
      torchOn.toggle()
      device.torchMode = torchOn ? .on : .off
      device.unlockForConfiguration()
      torchButton.setTitle(torchOn ? "关手电筒" : "手电筒", for: .normal)
    } catch {
      // Ignore torch toggle failure on unsupported devices.
    }
  }

  func metadataOutput(
    _ output: AVCaptureMetadataOutput,
    didOutput metadataObjects: [AVMetadataObject],
    from connection: AVCaptureConnection
  ) {
    guard !finished else { return }
    guard
      let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
      let value = readable.stringValue,
      !value.isEmpty
    else {
      return
    }
    let generator = UINotificationFeedbackGenerator()
    generator.notificationOccurred(.success)
    finish(with: ["status": "ok", "text": value])
  }

  private func stopSession() {
    if captureSession.isRunning {
      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        self?.captureSession.stopRunning()
      }
    }
  }

  private func finish(with payload: [String: Any]) {
    guard !finished else { return }
    finished = true
    stopSession()
    dismiss(animated: true) { [onFinish] in
      onFinish(payload)
    }
  }
}
