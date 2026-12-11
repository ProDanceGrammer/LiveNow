import Flutter
import UIKit

/// Clipboard images and statement files, plus files another app opens in
/// LiveNow (share sheet / "Open in": statements and pictures), plus what the
/// LiveNow Share Extension left on the shared pasteboard
/// ([shareBoardName], read when a `livenow-share://` link opens the app and
/// whenever the app becomes active). The delegate methods below match
/// FlutterPlugin.h (`application:openURL:options:`) and
/// FlutterSceneLifeCycle.h (`scene:willConnectToSession:options:`,
/// `scene:openURLContexts:`).
@objc(LivenowClipboardPlugin)
public class LivenowClipboardPlugin: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private static let maxFileBytes = 5 * 1024 * 1024
  /// One shared picture at most (a camera photo is 2-10 MB).
  private static let maxImageBytes = 30 * 1024 * 1024
  private static let maxImages = 20
  private static let statementExtensions: Set<String> = ["csv", "xlsx", "xls"]
  private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp", "tif", "tiff", "bmp", "gif"]

  /// Must match the Share Extension (ios_extras/share_extension). A named
  /// pasteboard is shared by the apps of one team, so no App Group is needed.
  static let shareBoardName = UIPasteboard.Name("io.livenow.share")
  static let shareScheme = "livenow-share"
  private static let statementTypes: [(uti: String, ext: String)] = [
    ("public.comma-separated-values-text", "csv"),
    ("public.delimited-values-text", "csv"),
    ("org.openxmlformats.spreadsheetml.sheet", "xlsx"),
    ("com.microsoft.excel.xls", "xls"),
  ]

  private var channel: FlutterMethodChannel?
  private var incoming: (name: String, bytes: Data)?
  private var incomingImages: [Data] = []

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "livenow_clipboard", binaryMessenger: registrar.messenger())
    let instance = LivenowClipboardPlugin()
    instance.channel = channel
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.addApplicationDelegate(instance)
    registrar.addSceneDelegate(instance)
    // The Share Extension may have left items while iOS refused to open the
    // app from it: pick them up whenever LiveNow comes to the front.
    NotificationCenter.default.addObserver(
      instance,
      selector: #selector(didBecomeActive),
      name: UIApplication.didBecomeActiveNotification,
      object: nil
    )
  }

  @objc private func didBecomeActive() {
    if takeShareBoard() { channel?.invokeMethod("incomingFile", arguments: nil) }
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "hasImages":
      result(UIPasteboard.general.hasImages)
    case "images":
      result(images())
    case "hasFiles":
      result(hasFiles())
    case "files":
      result(files())
    case "takeIncomingFile":
      if let file = incoming {
        incoming = nil
        result(["name": file.name, "bytes": FlutterStandardTypedData(bytes: file.bytes)])
      } else {
        result(nil)
      }
    case "takeIncomingImages":
      let images = incomingImages
      incomingImages = []
      result(images.map { FlutterStandardTypedData(bytes: $0) })
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Open in / share (application delegate)

  public func application(
    _ application: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    return take([url])
  }

  // MARK: - Open in / share (scene delegate)

  public func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    guard let contexts = connectionOptions?.urlContexts else { return false }
    return take(contexts.map { $0.url })
  }

  public func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    return take(URLContexts.map { $0.url })
  }

  /// Keeps the first statement file and every picture among [urls] (or, for
  /// a `livenow-share://` link, what the Share Extension left) and tells
  /// Dart. True only when something was handled.
  private func take(_ urls: [URL]) -> Bool {
    var handled = false
    for url in urls {
      if url.scheme == LivenowClipboardPlugin.shareScheme {
        handled = takeShareBoard() || handled
        continue
      }
      guard url.isFileURL else { continue }
      if incoming == nil, let file = readStatement(url) {
        incoming = file
        handled = true
      } else if let image = readImage(url) {
        addImage(image)
        handled = true
      }
    }
    if handled { channel?.invokeMethod("incomingFile", arguments: nil) }
    return handled
  }

  private func addImage(_ data: Data) {
    if incomingImages.count < LivenowClipboardPlugin.maxImages { incomingImages.append(data) }
  }

  /// A picture file read with security-scoped access: JPEG/PNG as they are,
  /// any other image type (HEIC from the camera) re-encoded as JPEG.
  private func readImage(_ url: URL) -> Data? {
    guard LivenowClipboardPlugin.imageExtensions.contains(url.pathExtension.lowercased()) else {
      return nil
    }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    guard let data = try? Data(contentsOf: url), data.count <= LivenowClipboardPlugin.maxImageBytes else {
      return nil
    }
    return LivenowClipboardPlugin.jpegOrPng(data)
  }

  /// JPEG and PNG bytes unchanged; anything UIImage can read as JPEG.
  static func jpegOrPng(_ data: Data) -> Data? {
    let head = [UInt8](data.prefix(4))
    if head.count >= 3, head[0] == 0xFF, head[1] == 0xD8, head[2] == 0xFF { return data }
    if head.count == 4, head == [0x89, 0x50, 0x4E, 0x47] { return data }
    return UIImage(data: data)?.jpegData(compressionQuality: 0.92)
  }

  /// Reads and clears what the Share Extension put on the shared pasteboard:
  /// items with `io.livenow.share.kind` ("image" / "file"),
  /// `io.livenow.share.name` and `io.livenow.share.data`. True when anything
  /// was taken.
  private func takeShareBoard() -> Bool {
    guard let board = UIPasteboard(name: LivenowClipboardPlugin.shareBoardName, create: false),
          board.numberOfItems > 0 else { return false }
    var handled = false
    for item in board.items {
      guard let data = item["io.livenow.share.data"] as? Data else { continue }
      let kind = (item["io.livenow.share.kind"] as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? "image"
      let name = (item["io.livenow.share.name"] as? Data).flatMap { String(data: $0, encoding: .utf8) } ?? "shared"
      if kind == "file" {
        let ext = (name as NSString).pathExtension.lowercased()
        if incoming == nil, LivenowClipboardPlugin.statementExtensions.contains(ext),
           data.count <= LivenowClipboardPlugin.maxFileBytes {
          incoming = (name, data)
          handled = true
        }
      } else if data.count <= LivenowClipboardPlugin.maxImageBytes,
                let image = LivenowClipboardPlugin.jpegOrPng(data) {
        addImage(image)
        handled = true
      }
    }
    board.items = []
    return handled
  }

  /// A csv/xlsx/xls file read with security-scoped access, at most 5 MB.
  private func readStatement(_ url: URL) -> (name: String, bytes: Data)? {
    guard LivenowClipboardPlugin.statementExtensions.contains(url.pathExtension.lowercased()) else {
      return nil
    }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
       size > LivenowClipboardPlugin.maxFileBytes {
      return nil
    }
    guard let data = try? Data(contentsOf: url), data.count <= LivenowClipboardPlugin.maxFileBytes else {
      return nil
    }
    return (url.lastPathComponent, data)
  }

  // MARK: - Clipboard files

  /// Types only, no content: iOS shows no "Allow Paste" prompt.
  private func hasFiles() -> Bool {
    let known = Set(LivenowClipboardPlugin.statementTypes.map { $0.uti } + ["public.file-url"])
    return UIPasteboard.general.types.contains { known.contains($0) }
  }

  private func files() -> [[String: Any]] {
    let pb = UIPasteboard.general
    var out: [[String: Any]] = []
    for i in 0..<pb.numberOfItems {
      let set = IndexSet(integer: i)
      let types = pb.types(forItemSet: set)?.first ?? []
      var found = false
      for t in LivenowClipboardPlugin.statementTypes where types.contains(t.uti) {
        if let data = pb.data(forPasteboardType: t.uti, inItemSet: set)?.first,
           data.count <= LivenowClipboardPlugin.maxFileBytes {
          out.append(["name": "statement.\(t.ext)", "bytes": FlutterStandardTypedData(bytes: data)])
          found = true
          break
        }
      }
      if found { continue }
      if types.contains("public.file-url"),
         let raw = pb.data(forPasteboardType: "public.file-url", inItemSet: set)?.first,
         let url = URL(dataRepresentation: raw, relativeTo: nil),
         let file = readStatement(url) {
        out.append(["name": file.name, "bytes": FlutterStandardTypedData(bytes: file.bytes)])
      }
    }
    return out
  }

  /// One entry per clipboard item that holds an image: JPEG/PNG bytes as they
  /// were copied, anything else (HEIC, a bare UIImage) re-encoded as JPEG.
  private func images() -> [FlutterStandardTypedData] {
    let pb = UIPasteboard.general
    var out: [FlutterStandardTypedData] = []
    for i in 0..<pb.numberOfItems {
      let set = IndexSet(integer: i)
      if let data = raw(pb, set) {
        out.append(FlutterStandardTypedData(bytes: data))
        continue
      }
      if let data = converted(pb, set) {
        out.append(FlutterStandardTypedData(bytes: data))
      }
    }
    return out
  }

  private func raw(_ pb: UIPasteboard, _ set: IndexSet) -> Data? {
    for type in ["public.jpeg", "public.png"] {
      if let data = pb.data(forPasteboardType: type, inItemSet: set)?.first {
        return data
      }
    }
    return nil
  }

  private func converted(_ pb: UIPasteboard, _ set: IndexSet) -> Data? {
    let types = pb.types(forItemSet: set)?.first ?? []
    for type in types {
      guard let data = pb.data(forPasteboardType: type, inItemSet: set)?.first,
            let image = UIImage(data: data) else { continue }
      if let jpeg = image.jpegData(compressionQuality: 0.92) { return jpeg }
    }
    if let values = pb.values(forPasteboardType: "public.image", inItemSet: set),
       let image = values.first as? UIImage,
       let jpeg = image.jpegData(compressionQuality: 0.92) {
      return jpeg
    }
    return nil
  }
}
