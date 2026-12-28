import AVFoundation
import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var thumbnailChannel: FlutterMethodChannel?
  private var clipboardChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController

    self.title = "Overhop"
    self.minSize = NSSize(width: 780, height: 560)
    configureInitialWindowFrame()

    RegisterGeneratedPlugins(registry: flutterViewController)
    registerNativeChannels(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  private func configureInitialWindowFrame() {
    let preferredSize = NSSize(width: 1160, height: 760)
    if let visibleFrame = self.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
      let width = min(preferredSize.width, visibleFrame.width)
      let height = min(preferredSize.height, visibleFrame.height)
      let originX = visibleFrame.origin.x + floor((visibleFrame.width - width) / 2.0)
      let originY = visibleFrame.origin.y + floor((visibleFrame.height - height) / 2.0)
      let targetFrame = NSRect(x: originX, y: originY, width: width, height: height)
      self.setFrame(targetFrame, display: true)
    } else {
      let currentOrigin = self.frame.origin
      self.setFrame(NSRect(origin: currentOrigin, size: preferredSize), display: true)
    }
  }

  private func registerNativeChannels(messenger: FlutterBinaryMessenger) {
    let thumb = FlutterMethodChannel(
      name: "overhop/thumbnail",
      binaryMessenger: messenger
    )
    thumb.setMethodCallHandler { [weak self] call, result in
      self?.handleThumbnailCall(call, result: result)
    }
    self.thumbnailChannel = thumb

    let clip = FlutterMethodChannel(
      name: "overhop/clipboard",
      binaryMessenger: messenger
    )
    clip.setMethodCallHandler { [weak self] call, result in
      self?.handleClipboardCall(call, result: result)
    }
    self.clipboardChannel = clip
  }

  private func handleThumbnailCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "videoFrame" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard
      let args = call.arguments as? [String: Any],
      let path = args["path"] as? String,
      !path.isEmpty
    else {
      result(FlutterError(code: "bad_args", message: "missing path", details: nil))
      return
    }

    let requestedSize = (args["size"] as? NSNumber)?.intValue ?? 640
    let maxDim = max(64, min(requestedSize, 2048))

    DispatchQueue.global(qos: .userInitiated).async {
      Self.extractVideoThumbnail(path: path, maxDim: maxDim) { data in
        DispatchQueue.main.async {
          if let data = data, !data.isEmpty {
            result(FlutterStandardTypedData(bytes: data))
          } else {
            result(nil)
          }
        }
      }
    }
  }

  private static func extractVideoThumbnail(
    path: String,
    maxDim: Int,
    completion: @escaping (Data?) -> Void
  ) {
    let url = URL(fileURLWithPath: path)
    let asset = AVURLAsset(url: url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: CGFloat(maxDim), height: CGFloat(maxDim))

    let targetTime = CMTime(seconds: 0.5, preferredTimescale: 600)

    if #available(macOS 13.0, *) {
      generator.generateCGImageAsynchronously(for: targetTime) { cgImage, _, _ in
        if let cgImage = cgImage {
          completion(Self.encodeJpeg(cgImage: cgImage))
          return
        }
        generator.generateCGImageAsynchronously(for: .zero) { fallbackImage, _, _ in
          if let fallbackImage = fallbackImage {
            completion(Self.encodeJpeg(cgImage: fallbackImage))
          } else {
            completion(nil)
          }
        }
      }
    } else {
      let cgImage: CGImage?
      if let primary = try? generator.copyCGImage(at: targetTime, actualTime: nil) {
        cgImage = primary
      } else {
        cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil)
      }
      if let cgImage = cgImage {
        completion(Self.encodeJpeg(cgImage: cgImage))
      } else {
        completion(nil)
      }
    }
  }

  private static func encodeJpeg(cgImage: CGImage) -> Data? {
    let rep = NSBitmapImageRep(cgImage: cgImage)
    return rep.representation(
      using: .jpeg,
      properties: [.compressionFactor: NSNumber(value: 0.82)]
    )
  }

  private func handleClipboardCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "readFilesOrImage" else {
      result(FlutterMethodNotImplemented)
      return
    }

    let args = call.arguments as? [String: Any]
    let tempDir = (args?["tempDir"] as? String) ?? ""
    let pasteboard = NSPasteboard.general

    // 1. Prefer copied local file URLs (e.g. Finder Cmd+C).
    if let urls = pasteboard.readObjects(
      forClasses: [NSURL.self],
      options: [.urlReadingFileURLsOnly: true]
    ) as? [URL], !urls.isEmpty {
      let existingPaths = urls
        .filter { $0.isFileURL }
        .map { $0.path }
        .filter { !$0.isEmpty && FileManager.default.fileExists(atPath: $0) }
      if !existingPaths.isEmpty {
        result(existingPaths)
        return
      }
    }

    // 2. Fall back to image data on the clipboard, saved as a temp PNG.
    if !tempDir.isEmpty,
      let image = NSImage(pasteboard: pasteboard),
      let tiff = image.tiffRepresentation,
      let rep = NSBitmapImageRep(data: tiff),
      let pngData = rep.representation(using: .png, properties: [:])
    {
      do {
        try FileManager.default.createDirectory(
          atPath: tempDir,
          withIntermediateDirectories: true,
          attributes: nil
        )
        let epochMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        let fileURL = URL(fileURLWithPath: tempDir, isDirectory: true)
          .appendingPathComponent("clipboard_\(epochMs).png")
        try pngData.write(to: fileURL, options: .atomic)
        result([fileURL.path])
        return
      } catch {
        result([String]())
        return
      }
    }

    result([String]())
  }
}
